"""List changed APK entries after a reproducibility failure."""

import hashlib
import re
import sys
import zipfile


def fingerprints(path):
    signature = re.compile(r"META-INF/(MANIFEST\.MF|[^/]+\.(DSA|EC|RSA|SF))")
    with zipfile.ZipFile(path) as archive:
        entries = {}
        for entry in archive.infolist():
            if entry.is_dir() or signature.fullmatch(entry.filename):
                continue
            if entry.filename in entries:
                raise ValueError(f"Duplicate entry in {path}: {entry.filename}")
            with archive.open(entry) as payload:
                entries[entry.filename] = (
                    hashlib.file_digest(payload, "sha256").hexdigest(),
                    entry.compress_type,
                    entry.compress_size,
                )
    return entries


upstream, rebuilt = map(fingerprints, sys.argv[1:])
changed = 0
for name in sorted(upstream.keys() | rebuilt.keys()):
    before, after = upstream.get(name), rebuilt.get(name)
    if before != after:
        changed += 1
        print(f"{name}\n  upstream: {before}\n  rebuilt: {after}")
print(f"{changed} ZIP entries differ in payload or compression metadata.")
if not changed:
    print("Entry ordering, offsets, ZIP metadata or signature-block handling may differ.")
