#!/usr/bin/env python3
"""Build the words that become part of the main dictionary: hot words and the words of many topics.

Files
  ay_hot.dict.yaml      hot words, from the state of build_hotwords.py
  ay_topics.dict.yaml   words of games and the like: common.txt and the Sogou lists in sources.json
  ay_topics.bin         which topic a word belongs to, read by data/rime/lua/ay_topics.lua
  ay_main.txt           what 万象 has added, changed and taken out since the version in since.txt, which the
                        oldest package in use came with; shared/words puts it into the lists of a package
  words.json            the manifest: version, size and sha256 of each file
  lists.json.gz         the parsed lists, so that a list that cannot be loaded today is not lost

librime loads the two dictionaries as "packs" of the main one (translator/packs). Their words then take
part in everything: sentences, initials, learning. A pack may only use syllables that the main dictionary
has, and these carry tones ("yuán shén"), which the Sogou lists lack: the tones come from the main
dictionary's characters.

The number behind a word in a Sogou list is only its place in the list, never how common the word is. So
common.txt says what people really type, and a word that several lists agree on counts more than one that a
single list has. All of them weigh little against everyday words; the ones of a topic somebody writes about
come up by themselves, see ay_topics.lua.

--refresh downloads the lists again and says whether one of them changed.

Standard library only; runs on Python 3.9+.
"""
from __future__ import annotations

import argparse
import collections
import concurrent.futures
import datetime as dt
import gzip
import hashlib
import json
import re
import struct
import sys
import unicodedata
import urllib.parse
from pathlib import Path

import build_hotwords as hot

HERE = Path(__file__).resolve().parent
MAIN = ("zi", "jichu", "duoyin", "diming", "mingren", "yiren")

COMMON, TITLE = 800, 2500             # weights of the words in common.txt; the second for lines with "!"
LISTED = {1: 60, 2: 250}              # in one list, in two; in three or more: 500
LONGER = 120                          # in one list, three characters or more
FULL = 30                             # only in one of the big lists that have every name
HOT = 400
MAX_LENGTH, MAX_FULL = 8, 6           # titles of quests and the like are no words; the second for the big lists
SURE = 40                             # so many words use a syllable that every release will have it
EVERYDAY = 3000                       # words that are this common belong to no topic, unless common.txt says so


# ------------------------------------------------------------- the main dictionary
def plain(syllable: str) -> str:
    """lüè → lve, yuán → yuan."""
    out = ""
    for c in unicodedata.normalize("NFD", syllable):
        if c == "\u0308":
            out = out[:-1] + "v"
        elif not unicodedata.combining(c):
            out += c
    return out


def same(a: str) -> str:
    """The Sogou lists write lue and nue."""
    return {"lue": "lve", "nue": "nve"}.get(a, a)


class Main:
    def __init__(self, root: Path) -> None:
        self.readings: dict[str, dict[str, int]] = collections.defaultdict(dict)
        self.words: dict[str, tuple[int, str]] = {}
        self.syllables: collections.Counter[str] = collections.Counter()
        for name in MAIN:
            path = next(iter(root.rglob(f"{name}.dict.yaml")), None)
            if path is None:
                raise SystemExit(f"the main dictionary has no {name}.dict.yaml")
            body = False
            with path.open(encoding="utf-8") as fh:
                for line in fh:
                    if not body:
                        body = line.startswith("...")
                        continue
                    part = line.rstrip("\n").split("\t")
                    if len(part) < 2 or line[0] == "#":
                        continue
                    weight = int(part[2]) if len(part) > 2 and part[2].isdigit() else 0
                    self.syllables.update(part[1].split())
                    if name == "zi":
                        known = self.readings[part[0]]
                        known[part[1]] = max(weight, known.get(part[1], 0))
                    elif weight > self.words.get(part[0], (-1, ""))[0]:
                        self.words[part[0]] = (weight, part[1])
        self.inside: dict[str, str] = {}

    def reading(self, char: str, toneless: str | None) -> str | None:
        """The usual reading of a character, of those without this tone."""
        found = [(weight, code) for code, weight in self.readings.get(char, {}).items()
                 if (toneless is None or plain(code) == same(toneless)) and self.syllables[code] >= SURE]
        return max(found)[1] if found else None

    def code(self, word: str, pinyin: list[str] | None) -> str | None:
        """The word's syllables with tones, or None if a character does not go with them."""
        if word in self.words:
            code = self.words[word][1]
            if pinyin is None or [plain(s) for s in code.split()] == [same(p) for p in pinyin]:
                return code if all(self.syllables[s] >= SURE for s in code.split()) else None
        out: list[str] = []
        i = 0
        while i < len(word):
            step = 1
            if pinyin is None:
                # 重庆 in a longer name is read like the word 重庆.
                for n in range(min(4, len(word) - i), 1, -1):
                    known = self.words.get(word[i:i + n])
                    if known and known[0] >= 100 and all(self.syllables[s] >= SURE for s in known[1].split()):
                        out += known[1].split()
                        step = n
                        break
                if step > 1:
                    i += step
                    continue
            one = self.reading(word[i], pinyin[i] if pinyin else None)
            if one is None:
                return None
            out.append(one)
            i += 1
        return " ".join(out)


# ------------------------------------------------------------- what goes in
def common_words(path: Path) -> dict[str, dict[str, tuple[int, list[str] | None]]]:
    """topic → word → (weight, pinyin if it is given)"""
    topics: dict[str, dict[str, tuple[int, list[str] | None]]] = {}
    here: dict[str, tuple[int, list[str] | None]] | None = None
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("## "):
            here = topics.setdefault(line[3:].strip(), {})
            continue
        if not line.strip() or line.startswith("#") or here is None:
            continue
        weight = TITLE if line.startswith("!") else COMMON
        for word, pinyin in re.findall(r"([^\s()!]+)(?:\(([a-z ]+)\))?", line):
            if hot.CJK.match(word) and word not in here:
                here[word] = (weight, pinyin.split() if pinyin else None)
    return topics


def load_lists(path: str | None) -> dict[str, dict]:
    if not path or not Path(path).is_file():
        return {}
    try:
        with gzip.open(path, "rt", encoding="utf-8") as fh:
            lists = json.load(fh)["lists"]
        return lists if isinstance(lists, dict) else {}
    except (OSError, ValueError, KeyError, EOFError) as exc:
        print(f"warning: ignoring {path}: {exc}", file=sys.stderr)
        return {}


def refresh(topics: list[dict], lists: dict[str, dict]) -> bool:
    """Downloads every list. One that fails stays as it was. Returns whether anything changed."""
    ids = sorted({i for topic in topics for i in topic.get("lists", []) + topic.get("full", [])})

    def one(number: int) -> tuple[int, bytes | None, str]:
        try:
            url = hot.SOGOU_URL.format(id=number, name=urllib.parse.quote("词库"))
            return number, hot.fetch(url, 3), ""
        except Exception as exc:  # the site or the list is not there today
            return number, None, str(exc)

    changed = False
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        for number, data, problem in pool.map(one, ids):
            key = str(number)
            if data is None:
                print(f"warning: list {number}: {problem}", file=sys.stderr)
                continue
            digest = hashlib.sha256(data).hexdigest()
            if lists.get(key, {}).get("sha256") == digest:
                continue
            try:
                info, entries = hot.parse_scel(data)
            except Exception as exc:
                print(f"warning: list {number}: {exc}", file=sys.stderr)
                continue
            words = sorted({(w, " ".join(p)) for w, p, _ in entries
                            if hot.valid_entry(w, p) and len(w) <= MAX_LENGTH})
            print(f"list {number} {info['title']}: {len(words)} words")
            lists[key] = {"sha256": digest, "title": info["title"], "words": words}
            changed = True
    for key in set(lists) - {str(i) for i in ids}:
        del lists[key]
        changed = True
    return changed


# ------------------------------------------------------------- what comes out
def dictionary(name: str, version: str, about: str, rows: list[tuple[str, str, int]]) -> bytes:
    rows.sort(key=lambda r: (-r[2], r[1], r[0]))
    head = (f"# AY-IME {about}\n"
            "# 由 tools/hotwords/build_words.py 自动生成，请勿手改。\n"
            "# 来源：common.txt 与搜狗拼音公开细胞词库，词条版权归原权利人所有。\n"
            f'---\nname: {name}\nversion: "{version}"\nsort: by_weight\n...\n')
    return (head + "".join(f"{w}\t{c}\t{n}\n" for w, c, n in rows)).encode("utf-8")


def fnv(text: str) -> int:
    h = 2166136261
    for b in text.encode("utf-8"):
        h = ((h ^ b) * 16777619) & 0xFFFFFFFF
    return h


def topic_table(topics: list[dict], member: dict[str, dict[int, int]]) -> bytes:
    """Header, names, for each the number of the general topic it is part of, then 6 bytes for each word and
    topic, sorted: hash, topic, how much the word tells."""
    names = [t["name"] for t in topics]
    parts = [str(names.index(t["part_of"]) + 1 if "part_of" in t else 0) for t in topics]
    head = "AYT1\n" + "\t".join(names) + "\n" + "\t".join(parts) + "\n"
    rows = sorted((fnv(word), topic, tells) for word, topics in member.items() for topic, tells in topics.items())
    return head.encode("utf-8") + b"".join(struct.pack(">IBB", *row) for row in rows)


def entries(root: Path) -> dict[str, dict[str, str]]:
    """list → "word\\tcode" → the whole line"""
    lists: dict[str, dict[str, str]] = {}
    for name in MAIN:
        mine = lists[name] = {}
        body = False
        with next(iter(root.rglob(f"{name}.dict.yaml"))).open(encoding="utf-8", newline="") as fh:
            for line in fh:
                line = line.rstrip("\r\n")
                if not body:
                    body = line == "..."
                elif line and line[0] != "#" and "\t" in line:
                    mine.setdefault("\t".join(line.split("\t", 2)[:2]), line)
    return lists


def changes(new: Path, before: list[Path], version: str, previous: str | None) -> bytes:
    """See shared/words/words.cpp, which reads it. Every word that was ever touched since the oldest package stays
    in it, as it is now, so it is right for a package with any version in between."""
    now = entries(new)
    touched: dict[str, set[str]] = {name: set() for name in MAIN}
    if previous and Path(previous).exists():
        mine: set[str] = set()
        for line in Path(previous).read_text(encoding="utf-8").splitlines()[1:]:
            if line[:1] == "=":
                mine = touched[line[1:]]
            elif line:
                mine.add("\t".join(line[1:].split("\t", 2)[:2]))
    for root in before:
        for name, old in entries(root).items():
            touched[name] |= {key for key in old.keys() | now[name].keys() if old.get(key) != now[name].get(key)}
    text, gone = [f"AYW1 {version}".strip()], 0
    for name, keys in touched.items():
        if keys:
            out = sorted(keys - now[name].keys())
            gone += len(out)
            text += [f"={name}", *("-" + key for key in out), *("+" + now[name][key] for key in sorted(keys & now[name].keys()))]
    count = sum(map(len, touched.values()))
    print(f"万象 {version}: {count - gone} words new or changed, {gone} taken out")
    return ("\n".join(text) + "\n").encode("utf-8")


def build(args: argparse.Namespace) -> int:
    config = json.loads(Path(args.sources).read_text(encoding="utf-8"))
    main = Main(Path(args.main_dir))
    lists = load_lists(args.lists)
    common = common_words(Path(args.common))
    topics = config["topics"]
    missing = set(common) - {t["name"] for t in topics}
    if missing:
        raise SystemExit(f"common.txt has topics that sources.json does not know: {missing}")

    member: dict[str, dict[int, int]] = collections.defaultdict(dict)
    weights: dict[str, tuple[int, str]] = {}
    left = collections.Counter()

    def put(word: str, weight: int, pinyin: list[str] | None) -> None:
        code = main.code(word, pinyin)
        if code is None:
            left["no reading"] += 1
        elif weight > max(weights.get(word, (0, ""))[0], main.words.get(word, (0, ""))[0]):
            weights[word] = (weight, code)

    for number, topic in enumerate(topics, 1):
        votes: collections.Counter[str] = collections.Counter()
        spelled: dict[str, str] = {}
        full: set[str] = set()
        for key in topic.get("lists", []):
            for word, pinyin in lists.get(str(key), {}).get("words", []):
                votes[word] += 1
                spelled.setdefault(word, pinyin)
        for key in topic.get("full", []):
            for word, pinyin in lists.get(str(key), {}).get("words", []):
                if len(word) <= MAX_FULL:
                    full.add(word)
                    spelled.setdefault(word, pinyin)
        mine = common.get(topic["name"], {})
        for word in mine.keys() | votes.keys() | full:
            by_itself = main.words.get(word, (0, ""))[0]
            if word in mine:
                weight, pinyin = mine[word]
                pinyin = pinyin or (spelled[word].split() if word in spelled else None)
            else:
                agree = votes[word] + (word in full)
                if votes[word] == 0:
                    if len(word) == 2:   # two characters that only one of the big lists has: mostly names
                        continue
                    weight = FULL
                elif agree == 1:
                    weight = LISTED[1] if len(word) == 2 else LONGER
                else:
                    weight = LISTED.get(agree, 500)
                pinyin = spelled[word].split()
            if len(word) > 1:
                put(word, weight, pinyin)
            if len(word) > 1 and (word in mine or by_itself < EVERYDAY):
                tells = 100 if by_itself < 300 else 50 if by_itself < 1500 else 15 if by_itself < 6000 else 0
                if word not in mine:
                    tells //= 2 if votes[word] else 4
                member[word][number] = tells
        print(f"{number:3} {topic['name']}: {len(mine)} common, {len(votes)} listed, {len(full)} in big lists")

    # A word that many topics have says nothing about any of them.
    for word, of in member.items():
        if len(of) >= 4:
            for number in of:
                of[number] = of[number] // len(of)

    hot_rows: list[tuple[str, str, int]] = []
    for word, item in hot.load_json(args.state).get("words", {}).items():
        if word in main.words or word in weights or not isinstance(item.get("pinyin"), str):
            continue
        code = main.code(word, item["pinyin"].split())
        if code:
            hot_rows.append((word, code, HOT if len(word) > 2 else HOT // 2))
    # Packages from before ay_main.txt do not read it. They get at least the new words this way.
    added = 0
    if args.since_dir:
        before = Main(Path(args.since_dir[0]))   # the oldest
        for word, (weight, code) in main.words.items():
            if word not in before.words and word not in weights and all(before.syllables[s] >= SURE for s in code.split()):
                weights[word] = (weight, code)
                added += 1
    topic_rows = [(word, code, weight) for word, (weight, code) in weights.items()]

    previous = hot.load_json(args.previous)
    today = dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date().strftime("%Y.%m.%d")
    # The version in the head of a dictionary stands for its own words, so that an unchanged one keeps its bytes.
    def stamp(rows: list[tuple[str, str, int]]) -> str:
        return hashlib.sha256(json.dumps(sorted(rows), ensure_ascii=False).encode()).hexdigest()[:12]

    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    made = {
        "ay_hot.dict.yaml": dictionary("ay_hot", stamp(hot_rows), "热词", hot_rows),
        "ay_topics.dict.yaml": dictionary("ay_topics", stamp(topic_rows), "主题词（游戏、动漫等）", topic_rows),
        "ay_topics.bin": topic_table(topics, member),
        "ay_main.txt": changes(Path(args.main_dir), [Path(d) for d in args.since_dir], args.main_version, args.previous_main),
    }
    files = []
    for name, data in made.items():
        (out / name).write_bytes(data)
        files.append({"file": name, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    if [f["sha256"] for f in previous.get("files", [])] == [f["sha256"] for f in files]:
        version = previous["version"]
        print(f"nothing new, still {version}")
    else:
        version, old = today, str(previous.get("version", ""))
        if old == today or old.startswith(today + "."):
            version = f"{today}.{int(old[len(today):].lstrip('.') or 0) + 1}"
    manifest = {
        "schema": 1, "name": "ay_words", "version": version,
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "count": len(hot_rows) + len(topic_rows), "files": files,
    }
    (out / "words.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{version}: {len(hot_rows)} hot words, {len(topic_rows)} words of {len(topics)} topics ({added} of them from 万象), "
          f"{len(member)} tagged, left out {dict(left)}; " + ", ".join(f"{f['file']} {f['size']}" for f in files))
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--sources", default=str(HERE / "sources.json"))
    p.add_argument("--common", default=str(HERE / "common.txt"))
    p.add_argument("--lists", help="lists.json.gz: read, and written by --refresh")
    p.add_argument("--refresh", action="store_true", help="download the lists (GitHub output 'lists')")
    p.add_argument("--state", help="state.json of build_hotwords.py")
    p.add_argument("--main-dir", help="directory with the main dictionary (*.dict.yaml)")
    p.add_argument("--main-version", default="", help="its version")
    p.add_argument("--since-dir", action="append", default=[], help="the same of the version in since.txt, then of the last one seen")
    p.add_argument("--previous-main", help="ay_main.txt as it was made from that")
    p.add_argument("--previous", help="words.json of the previous run")
    p.add_argument("--out-dir", default="out")
    args = p.parse_args()
    if args.refresh:
        lists = load_lists(args.lists)
        changed = refresh(json.loads(Path(args.sources).read_text(encoding="utf-8"))["topics"], lists)
        if not lists:
            print("error: no list could be downloaded", file=sys.stderr)
            return 2
        if changed:
            with gzip.GzipFile(args.lists, "wb", mtime=0) as fh:
                fh.write(json.dumps({"lists": lists}, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
        hot.set_output("lists", "true" if changed else "false")
        print("lists changed" if changed else "lists unchanged")
        return 0
    return build(args)


if __name__ == "__main__":
    sys.exit(main())
