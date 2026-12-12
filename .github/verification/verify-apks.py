"""Independently verify the distributable APKs and the native binaries they carry."""
from pathlib import Path
import hashlib
import json
import os
import re
import struct
import subprocess
import sys
import zipfile


PACKAGE = "com.github.dvbeckwitt.videre"
VERSION = os.environ["RELEASE_VERSION"]
VERSION_CODE_BASE = {"1.22.68": 610240, "1.22.69": 610250}[VERSION]
PIN = "e6f70a6eafad31f11a8d19eaf2458f4dbcbcf1944ea1699ef0598e008af7b3f5"
ABIS = {
    "armeabi-v7a": (1, 1, 40),
    "arm64-v8a": (2, 2, 183),
    "x86_64": (4, 2, 62),
}
NAMES = {
    "ffmpegkit", "ffmpegkit_abidetect", "avcodec", "avdevice", "avfilter",
    "avformat", "avutil", "swresample", "swscale", "flutter", "app",
}
TOOLS = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0"
EVIDENCE = Path("smoke-evidence")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def checksums(path):
    values = {}
    for line in path.read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *]([A-Za-z0-9_.-]+)", line)
        require(match is not None, "Malformed SHA256SUMS")
        digest, name = match.groups()
        require(name not in values, f"Duplicate checksum for {name}")
        values[name] = digest
    return values


def native_libraries(apk, abis):
    libraries = {abi: {} for abi in abis}
    with zipfile.ZipFile(apk) as z:
        for item in z.infolist():
            if not item.filename.startswith("lib/") or not item.filename.endswith(".so"):
                continue
            prefix, abi, name = item.filename.split("/")
            require(abi in libraries and name not in libraries[abi], f"Unexpected entry: {item.filename}")
            with z.open(item) as lib:
                header = lib.read(20)
                elf_class, machine = ABIS[abi][1:]
                require(len(header) == 20 and header[:4] == b"\x7fELF" and
                        header[4:6] == bytes((elf_class, 1)), f"Wrong ELF class or endian: {item.filename}")
                require(struct.unpack_from("<HH", header, 16) == (3, machine),
                        f"Wrong ELF shared object type or architecture: {item.filename}")
                digest = hashlib.sha256(header)
                while chunk := lib.read(1 << 20):
                    digest.update(chunk)
                libraries[abi][name] = digest.hexdigest()
    for abi, found in libraries.items():
        required = {f"lib{name}.so" for name in NAMES}
        require(required <= found.keys(), f"Missing {abi} libraries in {apk.name}: {required - found.keys()}")
    return libraries


def verify(apk, code, abis, expected_hash):
    with apk.open("rb") as stream:
        measured = hashlib.file_digest(stream, "sha256").hexdigest()
    require(measured == expected_hash, f"Published checksum mismatch: {apk.name}")
    cert = subprocess.check_output([TOOLS / "apksigner", "verify", "--verbose", "--print-certs", apk], text=True)
    (EVIDENCE / (apk.stem + "-signer.txt")).write_text(cert)
    subprocess.run([sys.executable, "tools/verify_apk_signing.py", PIN], input=cert, text=True, check=True)
    manifest = subprocess.check_output([TOOLS / "aapt", "dump", "badging", apk], text=True)
    (EVIDENCE / (apk.stem + "-manifest.txt")).write_text(manifest)
    package = next(line for line in manifest.splitlines() if line.startswith("package:"))
    for field, value in (("name", PACKAGE), ("versionCode", str(code)), ("versionName", VERSION)):
        require(f"{field}='{value}'" in package, f"Wrong {field} in {apk.name}: {package}")
    native = next(line for line in manifest.splitlines() if line.startswith("native-code:"))
    require(set(re.findall("'([^']+)'", native)) == abis, f"Wrong manifested ABI in {apk.name}: {native}")
    result = {"apk": apk.name, "sha256": measured, "code": code, "libraries": native_libraries(apk, abis)}
    print(f"Verified {apk.name}, {measured}, code {code}, native ELF {sorted(abis)}.", flush=True)
    return result


def main():
    directory = Path(sys.argv[1])
    sums = checksums(directory / "SHA256SUMS")
    packages = [verify(directory / f"app-{abi}-release.apk", VERSION_CODE_BASE + desc[0], {abi},
                       sums[f"app-{abi}-release.apk"]) for abi, desc in ABIS.items()]
    packages.append(verify(directory / "app-release.apk", VERSION_CODE_BASE, set(ABIS), sums["app-release.apk"]))
    (EVIDENCE / "signed-apks.json").write_text(json.dumps(
        {"source_commit": os.environ["SOURCE_SHA"], "package": PACKAGE, "version": VERSION,
         "signer": PIN, "apks": packages}, indent=2) + "\n")


if __name__ == "__main__":
    main()
