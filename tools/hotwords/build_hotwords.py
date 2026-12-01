#!/usr/bin/env python3
"""Build the AY-IME hot-word dictionary (ay_hotwords.dict.yaml).

Pipeline
  1. Download each Sogou cell dictionary listed in sources.json (.scel).
  2. Parse words and their pinyin.
  3. Merge with the previous state so words stay available after Sogou
     rotates them out, ageing out entries not seen for --max-age-days.
  4. Drop words the main dictionary (wanxiang) already has.
  5. Write ay_hotwords.dict.yaml, manifest.json and state.json.

The version only changes when the dictionary content changes, so clients
never download the same data twice.

Standard library only; runs on Python 3.9+.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import math
import re
import struct
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOGOU_URL = "https://pinyin.sogou.com/d/dict/download_cell.php?id={id}&name={name}"
USER_AGENT = "Mozilla/5.0 (compatible; AY-IME hotword builder)"
CJK = re.compile(r"^[㐀-䶿一-鿿\U00020000-\U0002ebef]+$")
SYLLABLE = re.compile(r"^[a-z]{1,6}$")


# --------------------------------------------------------------------- scel
class ScelError(ValueError):
    pass


def parse_scel(data: bytes) -> tuple[dict, list[tuple[str, list[str], int]]]:
    """Return (info, [(word, [pinyin...], frequency)]) from a Sogou .scel file."""
    if len(data) < 0x1544 or data[5:8] != b"CS\x01":  # "DCS"/"ECS" variants
        raise ScelError("not a Sogou scel file")

    def text(start: int, end: int) -> str:
        return data[start:end].decode("utf-16-le", "ignore").split("\x00", 1)[0].strip()

    groups, words_total = struct.unpack_from("<II", data, 0x120)
    info = {
        "title": text(0x130, 0x338),
        "category": text(0x338, 0x540),
        "description": text(0x540, 0xD40),
        "declared_words": words_total,
    }

    pos = 0x1540
    (count,) = struct.unpack_from("<I", data, pos)
    pos += 4
    table: dict[int, str] = {}
    for _ in range(count):
        idx, length = struct.unpack_from("<HH", data, pos)
        pos += 4
        table[idx] = data[pos:pos + length].decode("utf-16-le", "ignore")
        pos += length

    entries: list[tuple[str, list[str], int]] = []
    for _ in range(groups):
        same, plen = struct.unpack_from("<HH", data, pos)
        pos += 4
        if plen % 2:
            raise ScelError(f"corrupt pinyin index at {pos:#x}")
        idxs = struct.unpack_from(f"<{plen // 2}H", data, pos)
        pos += plen
        pinyin = [table.get(i, "") for i in idxs]
        for _ in range(same):
            (wlen,) = struct.unpack_from("<H", data, pos)
            pos += 2
            word = data[pos:pos + wlen].decode("utf-16-le", "ignore")
            pos += wlen
            (elen,) = struct.unpack_from("<H", data, pos)
            pos += 2
            ext = data[pos:pos + elen]
            pos += elen
            freq = struct.unpack_from("<H", ext, 0)[0] if len(ext) >= 2 else 0
            entries.append((word, pinyin, freq))
    return info, entries


# --------------------------------------------------------------------- io
def fetch(url: str, attempts: int = 4) -> bytes:
    last: Exception | None = None
    for i in range(attempts):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(req, timeout=60) as resp:
                return resp.read()
        except Exception as exc:  # network errors are retried
            last = exc
            time.sleep(2 ** i)
    raise RuntimeError(f"download failed: {url}: {last}")


def load_main_dictionary_words(root: Path) -> set[str]:
    """Collect words from every *.dict.yaml under root (wanxiang dicts)."""
    words: set[str] = set()
    for path in root.rglob("*.dict.yaml"):
        in_body = False
        with path.open(encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                if not in_body:
                    in_body = line.startswith("...")
                    continue
                if not line or line[0] in "#\n":
                    continue
                words.add(line.split("\t", 1)[0].strip())
    return words


# --------------------------------------------------------------------- build
def valid_entry(word: str, pinyin: list[str]) -> bool:
    if not (2 <= len(word) <= 12) or not CJK.match(word):
        return False
    if len(pinyin) != len(word):
        return False
    return all(SYLLABLE.match(p) for p in pinyin)


def weight_for(freq: int, seen_days: int) -> int:
    """Map Sogou frequency to a Rime weight. Recent words weigh a bit more."""
    base = 200 + int(120 * math.log1p(max(freq, 0)))
    return max(100, base - 2 * seen_days)


def build(args: argparse.Namespace) -> int:
    today = dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date()
    sources = json.loads(Path(args.sources).read_text(encoding="utf-8"))["sources"]

    state: dict[str, dict] = {}
    if args.state and Path(args.state).is_file():
        state = json.loads(Path(args.state).read_text(encoding="utf-8")).get("words", {})
        print(f"previous state: {len(state)} words")

    fetched = 0
    for src in sources:
        url = SOGOU_URL.format(id=src["id"], name=urllib.parse.quote(src["name"]))
        try:
            info, entries = parse_scel(fetch(url))
        except Exception as exc:
            print(f"warning: source {src['id']} {src['name']}: {exc}", file=sys.stderr)
            continue
        fetched += 1
        kept = 0
        for word, pinyin, freq in entries:
            if not valid_entry(word, pinyin):
                continue
            item = state.setdefault(word, {
                "pinyin": " ".join(pinyin), "freq": freq,
                "first_seen": today.isoformat(),
            })
            item["pinyin"] = " ".join(pinyin)
            item["freq"] = max(freq, int(item.get("freq", 0)))
            item["last_seen"] = today.isoformat()
            kept += 1
        print(f"{info['title']} ({info['description']}): {len(entries)} parsed, {kept} kept")

    if fetched == 0:
        print("error: no source could be downloaded", file=sys.stderr)
        return 2

    cutoff = today - dt.timedelta(days=args.max_age_days)
    state = {w: v for w, v in state.items()
             if dt.date.fromisoformat(v.get("last_seen", today.isoformat())) >= cutoff}

    excluded: set[str] = set()
    if args.exclude_dir:
        excluded = load_main_dictionary_words(Path(args.exclude_dir))
        print(f"main dictionary words: {len(excluded)}")

    rows = []
    for word, v in state.items():
        if word in excluded:
            continue
        age = (today - dt.date.fromisoformat(v["last_seen"])).days
        rows.append((word, v["pinyin"], weight_for(int(v.get("freq", 0)), age)))
    rows.sort(key=lambda r: (-r[2], r[1], r[0]))
    rows = rows[: args.max_words]

    body = "".join(f"{w}\t{p}\t{wt}\n" for w, p, wt in rows)
    digest = hashlib.sha256(body.encode("utf-8")).hexdigest()

    previous = {}
    if args.previous_manifest and Path(args.previous_manifest).is_file():
        previous = json.loads(Path(args.previous_manifest).read_text(encoding="utf-8"))
    if previous.get("content_sha256") == digest:
        version = previous["version"]
        print(f"content unchanged, keeping version {version}")
    else:
        version = today.strftime("%Y.%m.%d")
        if previous.get("version", "").startswith(version):
            n = previous["version"][len(version):].lstrip(".") or "0"
            version = f"{version}.{int(n) + 1}"

    header = (
        "# AY-IME 每日热词\n"
        "# 由 tools/hotwords/build_hotwords.py 自动生成，请勿手改。\n"
        "# 来源：搜狗拼音公开细胞词库，词条版权归原权利人所有。\n"
        "---\n"
        "name: ay_hotwords\n"
        f'version: "{version}"\n'
        "sort: by_weight\n"
        "...\n"
    )
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    dict_path = out / "ay_hotwords.dict.yaml"
    dict_bytes = (header + body).encode("utf-8")
    dict_path.write_bytes(dict_bytes)

    manifest = {
        "schema": 1,
        "name": "ay_hotwords",
        "version": version,
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "count": len(rows),
        "file": dict_path.name,
        "size": len(dict_bytes),
        "sha256": hashlib.sha256(dict_bytes).hexdigest(),
        "content_sha256": digest,
        "sources": [f"sogou:{s['id']}" for s in sources],
    }
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
                                       encoding="utf-8")
    (out / "state.json").write_text(json.dumps({"words": state}, ensure_ascii=False,
                                               separators=(",", ":")), encoding="utf-8")
    print(f"version {version}: {len(rows)} words, {len(dict_bytes)} bytes")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out-dir", default="out")
    p.add_argument("--sources", default=str(HERE / "sources.json"))
    p.add_argument("--state", help="state.json from the previous run")
    p.add_argument("--previous-manifest", help="manifest.json from the previous run")
    p.add_argument("--exclude-dir", help="directory with the main dictionary (*.dict.yaml)")
    p.add_argument("--max-age-days", type=int, default=365)
    p.add_argument("--max-words", type=int, default=60000)
    return build(p.parse_args())


if __name__ == "__main__":
    sys.exit(main())
