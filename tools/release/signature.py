#!/usr/bin/env python3
"""The signature of an APK, kept apart from the package.

The key never goes to GitHub: the package is signed on another machine, and only what signing
changed (the signature, the padding, the list of files) goes into the repository. The package
GitHub built and this file give the signed package again, byte for byte.

  signature.py make  unsigned.apk signed.apk out.sig
  signature.py apply unsigned.apk in.sig     out.apk
"""
import hashlib
import json
import struct
import sys
import zipfile
import zlib

MAGIC = b"AYSIG1\n"


def contents(path):
    """Name -> (offset, length) of the bytes of every file, as they are stored."""
    found = {}
    with zipfile.ZipFile(path) as z, open(path, "rb") as f:
        for i in z.infolist():
            f.seek(i.header_offset + 26)
            name, extra = struct.unpack("<HH", f.read(4))
            found[i.filename] = (i.header_offset + 30 + name + extra, i.compress_size)
    return found


def make(unsigned, signed, out):
    a, b = open(unsigned, "rb").read(), open(signed, "rb").read()
    old, steps, rest, at = contents(unsigned), [], [], 0
    for name, (start, size) in sorted(contents(signed).items(), key=lambda x: x[1]):
        source = old.get(name, (0, -1))
        if size < 64 or source[1] != size or a[source[0]:source[0] + size] != b[start:start + size]:
            continue   # goes into the signature file as it is
        rest.append(b[at:start])
        steps.append([start - at, source[0], size])
        at = start + size
    rest.append(b[at:])
    steps.append([len(b) - at, 0, 0])
    head = json.dumps({"unsigned": hashlib.sha256(a).hexdigest(), "signed": hashlib.sha256(b).hexdigest(),
                       "steps": steps}, separators=(",", ":")).encode()
    with open(out, "wb") as f:
        f.write(MAGIC + zlib.compress(struct.pack("<I", len(head)) + head + b"".join(rest), 9))


def apply(unsigned, signature, out):
    a, s = open(unsigned, "rb").read(), open(signature, "rb").read()
    if not s.startswith(MAGIC):
        sys.exit(f"{signature} is not a signature file")
    s = zlib.decompress(s[len(MAGIC):])
    size = struct.unpack("<I", s[:4])[0]
    head, at = json.loads(s[4:4 + size]), 4 + size
    if hashlib.sha256(a).hexdigest() != head["unsigned"]:
        sys.exit(f"{signature} belongs to another build than {unsigned}")
    parts = []
    for own, start, length in head["steps"]:
        parts += [s[at:at + own], a[start:start + length]]
        at += own
    b = b"".join(parts)
    if hashlib.sha256(b).hexdigest() != head["signed"]:
        sys.exit("the signed package came out wrong")
    with open(out, "wb") as f:
        f.write(b)


if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[1] not in ("make", "apply"):
        sys.exit(__doc__)
    {"make": make, "apply": apply}[sys.argv[1]](*sys.argv[2:])
