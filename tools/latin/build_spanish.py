#!/usr/bin/env python3
"""Builds the Spanish tables that both keyboards read (data/latin).

  es_words.tsv  word <TAB> one character: how common it is, "!" (rare) … "v" (very common), "!" also for
                words that are never offered. Sorted by the bytes of the word without accents and
                capitals ("españa" as "espana"), so that everything that begins with what was typed
                is in one place of the mapped file.
  es_letters.bin  which letter comes next, as letters.bin (tools/predict/build_predict.py) with no pinyin.
  es_next.tsv   word, or two words with a space <TAB> what often follows, best first, separated by
                spaces. "^" is the beginning of a sentence. Sorted by the bytes of the key.

Sources: the Spanish word list of Android's keyboard (Apache License 2.0) and the Spanish sentences
of Tatoeba (CC BY 2.0), both named in THIRD_PARTY_NOTICES.md.

Usage: build_spanish.py <es_wordlist.combined.gz> <spa_sentences.tsv.bz2> <output folder>
"""
import bz2
import collections
import gzip
import math
import re
import struct
import sys
import unicodedata
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "predict"))
from build_predict import letter_model, pack  # noqa: E402

LETTERS = "a-záéíóúüñ"
WORD = re.compile(f"[{LETTERS}{LETTERS.upper()}]+")
FOLD = str.maketrans("áéíóúüñ", "aeiouun")
NAMES_FROM = 100        # rarer names are mostly foreign ones
# The example sentences are about a few people and a few towns.
CAST = {"tom", "tomás", "mary", "maría", "mari", "marie", "ken", "bob", "john", "mike", "jim", "bill", "nancy", "boston",
        "tatoeba", "australia", "yanni", "ziri", "sami", "layla", "esperanto"}


def fold(word):
    return word.lower().translate(FOLD)


def main():
    listed, sentences, out = sys.argv[1], sys.argv[2], Path(sys.argv[3])
    words = {}
    for line in gzip.open(listed, "rt", encoding="utf-8"):
        m = re.match(r" word=([^,]*),f=(\d+),flags=([^,]*)", line)
        if not m or not WORD.fullmatch(m[1]) or m[3] == "abbreviation":
            continue
        word, f = m[1], int(m[2])
        if word != word.lower() and (f < NAMES_FROM or word.isupper()):
            continue
        words[word] = f
    small = {w for w in words if w == w.lower()}

    ones, twos, threes = (collections.Counter() for _ in range(3))
    for line in bz2.open(sentences, "rt", encoding="utf-8"):
        text = unicodedata.normalize("NFC", line.rstrip("\n").split("\t")[-1])
        for part in re.split(r"[^\w\s¿¡]+", text):
            row = []
            for token in WORD.findall(part):
                low = token.lower()
                # Capitals at the beginning say nothing; names are only in the list with one.
                row.append(low if low in small else low.capitalize() if low.capitalize() in words else token)
            for i, word in enumerate(row):
                ones[word] += 1
                before = row[i - 1] if i else "^"
                twos[before, word] += 1
                if i:
                    threes[(row[i - 2] if i > 1 else "^", before), word] += 1

    # How common a word is: half by the list (articles, books), half by how people talk. Logarithms.
    top = max(ones.values())
    score = {}
    for word, f in words.items():
        spoken = 210 + 21 * math.log(ones[word] / top) if ones[word] else 0
        score[word] = 0 if f < 10 else max(f / 2 + max(spoken, 0) / 2, f * 0.62 if ones[word] < 3 else 0)
    lines = [f"{w}\t{chr(33 + min(85, round(s / 2.6)))}\n" for w, s in sorted(score.items(), key=lambda x: (fold(x[0]).encode(), x[0].encode()))]
    out.mkdir(parents=True, exist_ok=True)
    (out / "es_words.tsv").write_text("".join(lines), encoding="utf-8")

    spelled = [(fold(w), math.sqrt(ones[w] + 2 ** (words[w] / 14))) for w in words if score[w] > 0]
    pinyin, letters = pack({}), pack(letter_model(spelled))
    (out / "es_letters.bin").write_bytes(b"AYLM\x01\0\0\0" + struct.pack("<I", len(pinyin)) + pinyin + letters)

    def offered(word):
        return score.get(word, 0) > 0 and word.lower() not in CAST

    table = {}
    for counted, least, count in ((twos, 4, 8), (threes, 6, 5)):
        after = collections.defaultdict(list)
        for (key, word), n in counted.items():
            if n >= least and offered(word):
                after[key].append((-n, word))
        for key, found in after.items():
            name = " ".join(key) if isinstance(key, tuple) else key
            if any(k.lower() in CAST for k in name.split()):
                continue
            total = -sum(n for n, _ in found)
            best = [w for n, w in sorted(found)[:count] if -n * 60 >= total]
            if best:
                table[name.lower()] = best
    rows = [f"{k}\t{' '.join(v)}\n" for k, v in sorted(table.items(), key=lambda x: x[0].encode())]
    (out / "es_next.tsv").write_text("".join(rows), encoding="utf-8")
    print(f"{len(lines)} words, {len(rows)} beginnings; {sum(len(x.encode()) for x in lines)} + {sum(len(x.encode()) for x in rows)} bytes")


if __name__ == "__main__":
    main()
