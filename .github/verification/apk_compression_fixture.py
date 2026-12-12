import argparse
import hashlib
import json
import re
import struct
import zipfile
from pathlib import Path


MANIFEST = 'AndroidManifest.xml'
NATIVE_LIBRARY = re.compile(r'lib/[^/]+/[^/]+\.so\Z')
V1_SIGNATURE = re.compile(r'META-INF/(MANIFEST\.MF|[^/]+\.(SF|RSA|DSA|EC))\Z', re.I)
ANDROID_EXTRACT_NATIVE_LIBS = 0x010104EA


def patch_manifest(contents, extract):
    modified = bytearray(contents)
    xml_type, xml_header, xml_size = struct.unpack_from('<HHI', contents)
    if xml_type != 3 or xml_size != len(contents):
        raise ValueError('Expected an unmodified Android binary XML document')
    resource_ids = ()
    values = []
    offset = xml_header
    while offset < xml_size:
        kind, header_size, size = struct.unpack_from('<HHI', contents, offset)
        if header_size < 8 or size < header_size or offset + size > xml_size:
            raise ValueError('Invalid Android XML chunk')
        start = offset + header_size
        if kind == 0x0180:
            count = (size - header_size) // 4
            resource_ids = struct.unpack_from(f'<{count}I', contents, start)
        if kind == 0x0102:
            attr_offset, attr_size, attr_count = struct.unpack_from('<HHH', contents, start + 8)
            for index in range(attr_count):
                entry = start + attr_offset + index * attr_size
                _, name, raw, value_size, _, value_type, value = struct.unpack_from('<IIIHBBI', contents, entry)
                if name < len(resource_ids) and resource_ids[name] == ANDROID_EXTRACT_NATIVE_LIBS:
                    if raw != 0xFFFFFFFF or value_size != 8 or value_type != 0x12 or value != 0:
                        raise ValueError('Expected an explicitly disabled native extraction flag')
                    values.append(entry + 16)
        offset += size
    if len(values) != 1:
        raise ValueError('Expected exactly one native extraction flag')
    struct.pack_into('<I', modified, values[0], 0xFFFFFFFF if extract else 0)
    return bytes(modified)


def build_pair(source, output):
    output.mkdir(parents=True, exist_ok=True)
    variants = {'stored': output / 'stored-input.apk', 'deflate': output / 'deflate-input.apk'}
    payloads = {}
    with zipfile.ZipFile(source) as original:
        for variant, path in variants.items():
            extract = variant == 'deflate'
            with zipfile.ZipFile(path, 'w') as modified:
                for original_entry in original.infolist():
                    name = original_entry.filename
                    if V1_SIGNATURE.fullmatch(name):
                        continue
                    contents = original.read(original_entry)
                    entry = zipfile.ZipInfo(name, original_entry.date_time)
                    entry.create_system = original_entry.create_system
                    entry.external_attr = original_entry.external_attr
                    if name == MANIFEST:
                        contents = patch_manifest(contents, extract)
                    if NATIVE_LIBRARY.fullmatch(name):
                        if original_entry.compress_type != zipfile.ZIP_STORED:
                            raise ValueError(f'Expected original library to use STORED: {name}')
                        method = zipfile.ZIP_DEFLATED if extract else zipfile.ZIP_STORED
                    else:
                        method = original_entry.compress_type
                    modified.writestr(entry, contents, compress_type=method, compresslevel=6)
        for entry in original.infolist():
            if not V1_SIGNATURE.fullmatch(entry.filename):
                if entry.filename in payloads:
                    raise ValueError(f'Duplicate entry: {entry.filename}')
                payloads[entry.filename] = hashlib.sha256(original.read(entry)).hexdigest()
    return variants, payloads


def verify_pair(variants, payloads):
    libraries = {}
    manifests = {}
    report = {}
    for variant, path in variants.items():
        with zipfile.ZipFile(path) as archive:
            archive_contents = archive.infolist()
            names = [entry.filename for entry in archive_contents]
            if list(payloads) != names:
                raise ValueError(f'{variant}: entries differ from the source')
            type_expected = zipfile.ZIP_DEFLATED if variant == 'deflate' else zipfile.ZIP_STORED
            native = [entry for entry in archive_contents if NATIVE_LIBRARY.fullmatch(entry.filename)]
            if not native or any(entry.compress_type != type_expected for entry in native):
                raise ValueError(f'{variant}: native entries use an unexpected compression method')
            for entry in archive_contents:
                contents = archive.read(entry)
                if entry.filename == MANIFEST:
                    manifests[variant] = contents
                elif hashlib.sha256(contents).hexdigest() != payloads[entry.filename]:
                    raise ValueError(f'{variant}: payload changed: {entry.filename}')
            libraries[variant] = [entry.filename for entry in native]
            report[variant] = {
                'entries': len(names),
                'native_entries': len(native),
                'native_bytes': sum(entry.file_size for entry in native),
                'native_zip_bytes': sum(entry.compress_size for entry in native),
                'non_native_zip_bytes': sum(entry.compress_size for entry in archive_contents if entry not in native),
                'unsigned_unaligned_apk_bytes': path.stat().st_size,
            }
    if (hashlib.sha256(manifests['stored']).hexdigest() != payloads[MANIFEST]
            or patch_manifest(manifests['stored'], True) != manifests['deflate']
            or libraries['stored'] != libraries['deflate']):
        raise ValueError('Variants differ outside the expected manifest flag and ZIP method')
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Prepare payload-matched test APKs from a stored-JNI Videre release APK.')
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    variants, payloads = build_pair(args.source, args.output)
    report = verify_pair(variants, payloads)
    report['source'] = {'apk_bytes': args.source.stat().st_size, 'apk_sha256': hashlib.file_digest(args.source.open('rb'), 'sha256').hexdigest()}
    (args.output / 'archive.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
