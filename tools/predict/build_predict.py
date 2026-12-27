#!/usr/bin/env python3
"""Builds what the iOS keyboard needs to look ahead, from the 万象 dictionaries.

  next_words.tsv  word <TAB> its likely continuations, best first, separated by spaces.
                  Sorted by the UTF-8 bytes of the word (the keyboard searches the mapped file).
  letters.bin     which letter comes next in pinyin and in English, given up to three letters
                  before it: the language model behind the touch areas of the keys
                  (ios/Shared/Predict/LetterModel.swift describes the format).

Usage: build_predict.py <folder with dicts/> <output folder>
"""
import collections
import math
import struct
import sys
import unicodedata
from pathlib import Path

MAX_WORD = 7            # characters of word + continuation
CONTINUATIONS = 8
MIN_COUNT = 400         # rarer phrases are noise in a list of suggestions
FLOOR = 0.1             # share of the probability spread over all letters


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


def is_han(text):
    return all("\u4e00" <= c <= "\u9fff" for c in text)


def next_words(words):
    heads = collections.defaultdict(list)
    for word, count in words.items():
        if count < MIN_COUNT or not 2 <= len(word) <= MAX_WORD or not is_han(word):
            continue
        for cut in range(1, len(word)):
            head = word[:cut]
            if cut == 1 or head in words:
                heads[head].append((count, word[cut:]))
    lines = []
    for head, tails in heads.items():
        tails.sort(key=lambda x: (-x[0], x[1]))
        best = tails[0][0]
        chosen = []
        for count, tail in tails:
            if count * 400 < best:
                break
            # "不同" next to "不同的" is one suggestion, not two.
            if any(tail == c + "的" or c == tail + "的" for c in chosen):
                continue
            chosen.append(tail)
            if len(chosen) == CONTINUATIONS:
                break
        lines.append((head.encode(), " ".join(chosen)))
    lines.sort()
    return b"".join(head + b"\t" + tails.encode() + b"\n" for head, tails in lines), len(lines)


def plain(pinyin):
    text = unicodedata.normalize("NFD", pinyin.replace("ü", "v").replace("ǖ", "v").replace("ǘ", "v")
                                 .replace("ǚ", "v").replace("ǜ", "v").lower())
    return "".join(c for c in text if "a" <= c <= "z")


def letter_model(counted):
    """counted: (letters, weight). Interpolates orders 0…3 and quantises -ln p."""
    grams = [collections.defaultdict(lambda: [0.0] * 26) for _ in range(4)]
    for letters, weight in counted:
        text = "^" + letters
        for i in range(1, len(text)):
            c = ord(text[i]) - 97
            for order in range(4):
                if order <= i:
                    grams[order][text[i - order:i]][c] += weight
    probs = {}

    def prob(context):
        if context in probs:
            return probs[context]
        lower = prob(context[1:]) if context else [1 / 26] * 26
        counts = grams[len(context)].get(context)
        if counts:
            total = sum(counts)
            kinds = sum(1 for c in counts if c)
            keep = total / (total + 40.0 * kinds)
            lower = [keep * c / total + (1 - keep) * p for c, p in zip(counts, lower)]
        probs[context] = lower
        return lower

    out = {}
    for order in range(4):
        for context in grams[order]:
            p = [(1 - FLOOR) * x + FLOOR / 26 for x in prob(context)]
            out[context] = bytes(min(255, round(-math.log(x) * 32)) for x in p)
    return out


def pack(model):
    """count, then per context (sorted): code (UInt32, base 28, "^" = 1, "a" = 2 …) and 26 bytes of -32·ln p."""
    def code(context):
        value = 0
        for c in context:
            value = value * 28 + (1 if c == "^" else ord(c) - 95)
        return value
    items = sorted((code(k), v) for k, v in model.items())
    return struct.pack("<I", len(items)) + b"".join(struct.pack("<I", k) + v for k, v in items)


def main():
    source, out = Path(sys.argv[1]) / "dicts", Path(sys.argv[2])
    words = {}
    spelled = []
    for name in ("jichu.dict.yaml", "zi.dict.yaml"):
        for word, pinyin, count in rows(source / name):
            words[word] = max(words.get(word, 0), count)
            if len(word) <= 4:
                spelled.append((plain(pinyin), math.sqrt(count)))
    english = [(plain(word), math.sqrt(count)) for word, _, count in rows(source / "en.dict.yaml") if word.isalpha()]
    out.mkdir(parents=True, exist_ok=True)
    table, heads = next_words(words)
    (out / "next_words.tsv").write_bytes(table)
    parts = [pack(letter_model([(t, w) for t, w in x if t])) for x in (spelled, english)]
    (out / "letters.bin").write_bytes(b"AYLM\x01\0\0\0" + struct.pack("<I", len(parts[0])) + b"".join(parts))
    print(f"next_words.tsv: {heads} words, {len(table)} bytes; letters.bin: {sum(map(len, parts))} bytes")


if __name__ == "__main__":
    main()
