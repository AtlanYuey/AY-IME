#!/usr/bin/env python3
"""Builds data/rime/ay_syllables.bin, by which data/rime/lua/ay_fix.lua judges pinyin with a typo in it:
how likely one syllable follows another, counted in the 万象 dictionaries.

  line 1          the N syllables (without tones), separated by spaces
  then (N+1)*N    one byte each: -10 * ln P(column | row), at most 255. Row 0: at the beginning.

Usage: build_syllables.py <folder with dicts/> <output file>
"""
import collections
import math
import sys
import unicodedata
from pathlib import Path

FILES = ["zi", "jichu", "duoyin", "diming", "mingren", "yiren"]
OWN = 0.75              # share of the pair itself; the rest is how frequent the second syllable is


def plain(pinyin):
    text = unicodedata.normalize("NFD", pinyin.lower().replace("ü", "v"))
    text = text.replace("u\u0308", "v")
    return "".join(c for c in text if not unicodedata.combining(c)).split()


def rows(path):
    inside = False
    with open(path, encoding="utf-8") as f:
        for line in f:
            if not inside:
                inside = line.startswith("...")
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3 and parts[2].isdigit() and not line.startswith("#"):
                yield parts[0], parts[1], int(parts[2])


def main():
    folder, out = Path(sys.argv[1]), Path(sys.argv[2])
    first, single, pair = collections.Counter(), collections.Counter(), collections.Counter()
    for name in FILES:
        path = folder / "dicts" / f"{name}.dict.yaml"
        if not path.exists():
            continue
        for word, pinyin, count in rows(path):
            s = plain(pinyin)
            if len(s) != len(word) or not all(x.isascii() and x.isalpha() for x in s):
                continue
            # A character by itself is part of many words; what it adds is small.
            weight = count / (10 if len(s) == 1 else 1)
            first[s[0]] += weight
            for x in s:
                single[x] += weight
            for a, b in zip(s, s[1:]):
                pair[a, b] += weight
    names = sorted(x for x, n in single.items() if n >= 30 and (len(x) > 1 or x in "aoe"))
    known = set(names)
    total = sum(single[x] for x in names)
    begin = sum(first[x] for x in names)
    after = collections.Counter()
    for (a, b), n in pair.items():
        if a in known and b in known:
            after[a] += n

    def byte(p):
        return max(0, min(255, round(-10 * math.log(max(p, 1e-12)))))

    data = bytearray()
    for b in names:
        data.append(byte(0.9 * first[b] / begin + 0.1 * single[b] / total))
    for a in names:
        for b in names:
            own = pair[a, b] / after[a] if after[a] else 0
            data.append(byte(OWN * own + (1 - OWN) * single[b] / total))
    out.write_bytes(" ".join(names).encode() + b"\n" + bytes(data))
    print(len(names), "syllables,", out.stat().st_size, "bytes")
    print(" ".join(names))


if __name__ == "__main__":
    main()
