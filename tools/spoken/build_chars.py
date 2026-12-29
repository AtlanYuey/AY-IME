#!/usr/bin/env python3
"""Which character is meant when only one syllable or one letter is typed: data/rime/ay_chars.txt

The weights of single characters in 万象 come from written text cut into words: 不 is mostly part of
不是 there, so that "b" gave 吧, 把 and 被 first, and 在 and 再 count the same. Here characters are
counted that stand alone in sentences the way people say them (Tatoeba, CC BY 2.0 FR), and mixed with
the weights of 万象 where there are few of them.

    pip install jieba pypinyin opencc-python-reimplemented
    curl -O https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2
    python tools/spoken/build_chars.py cmn_sentences.tsv.bz2 <万象>/dicts/zi.dict.yaml data/rime/ay_chars.txt

One line for each key: the letters or the digits on nine keys, then characters with -100 times the
natural logarithm of how likely each one is.
"""
import bz2, collections, logging, math, random, sys

TONES = str.maketrans("āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜüńňǹ", "aaaaeeeeiiiioooouuuuvvvvvnnn")
DIGITS = str.maketrans("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999")
FEW = 60            # so many characters counted weigh as much as the dictionary
MOST = 24           # characters for one key
RARE = 0.0015       # a character has to be this likely to be listed
# Written differently, or names that only occur in these sentences.
SKIP = set("著妳祂袮牠莉玛")
HELD_BACK = 6000    # sentences for the test (--test)


def initial(code):
    return code[:2] if code[:2] in ("zh", "ch", "sh") else code[:1]


def count(path, held_back):
    import jieba
    from opencc import OpenCC
    from pypinyin import Style, lazy_pinyin
    jieba.setLogLevel(logging.ERROR)
    simple = OpenCC("t2s")
    sentences = set()
    with bz2.open(path, "rt", encoding="utf-8") as file:
        for line in file:
            parts = line.rstrip("\n").split("\t")
            if len(parts) == 3 and 3 <= len(parts[2]) <= 30:
                sentences.add(simple.convert(parts[2]))
    sentences = sorted(sentences)
    random.seed(7)
    random.shuffle(sentences)
    counts = collections.Counter()
    for sentence in sentences[held_back:]:
        codes = lazy_pinyin(sentence, style=Style.NORMAL, errors=lambda x: [""] * len(x))
        if len(codes) != len(sentence):
            continue
        at = 0
        for word in jieba.lcut(sentence, HMM=False):
            if len(word) == 1 and "\u4e00" <= word <= "\u9fff" and codes[at] and word not in SKIP:
                counts[codes[at], word] += 1
            at += len(word)
    return counts


def dictionary(path):
    weights = collections.Counter()
    for line in open(path, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) == 3 and parts[2].isdigit() and len(parts[0]) == 1:
            code = parts[1].translate(TONES)
            weights[code, parts[0]] = max(weights[code, parts[0]], int(parts[2]))
    return weights


def main():
    arguments = [a for a in sys.argv[1:] if a != "--test"]
    counts = count(arguments[0], HELD_BACK if "--test" in sys.argv else 0)
    weights = dictionary(arguments[1])
    keys = collections.defaultdict(lambda: (collections.Counter(), collections.Counter()))
    for which, source in enumerate((counts, weights)):
        for (code, char), number in source.items():
            # On nine keys 94 is yi or xi; nobody types it for zh.
            for key in {code, initial(code), code[:1], code.translate(DIGITS), code[:1].translate(DIGITS)}:
                keys[key][which][char] += number
    lines = []
    for key, (spoken, written) in sorted(keys.items()):
        n, all_written = sum(spoken.values()), sum(written.values())
        if not all_written:
            continue
        # A letter stands for many syllables, and the sentences say little about rare characters.
        few = FEW * (4 if len(key) == 1 else 1)
        mixed = {c: (spoken[c] + few * written[c] / all_written) / (n + few) for c in set(spoken) | set(written)}
        best = sorted((c for c in mixed if mixed[c] >= RARE), key=lambda c: (-mixed[c], c))[:MOST]
        lines.append(key + "\t" + "".join(f"{c}{round(-100 * math.log(mixed[c]))}" for c in best) + "\n")
    with open(arguments[2], "w", encoding="utf-8", newline="\n") as out:
        out.writelines(lines)
    print(len(lines), "keys,", sum(counts.values()), "characters counted")


if __name__ == "__main__":
    main()
