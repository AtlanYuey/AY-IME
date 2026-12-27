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

--check only downloads the sources and compares them (plus --upstream
values such as the wanxiang release tag) with the fingerprint stored in the
previous manifest, so the scheduled workflow can poll often and rebuild only
when something upstream actually changed.

Standard library only; runs on Python 3.9+.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import math
import os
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


MAX_DOWNLOAD_BYTES = 50 * 1024 * 1024


# --------------------------------------------------------------------- scel
class ScelError(ValueError):
    pass


def parse_scel(data: bytes) -> tuple[dict, list[tuple[str, list[str], int]]]:
    """Return (info, [(word, [pinyin...], frequency)]) from a Sogou .scel file."""
    n = len(data)
    if n < 0x1544 or data[5:8] != b"CS\x01":  # "DCS"/"ECS" variants
        raise ScelError("not a Sogou scel file")

    def require(pos: int, need: int) -> None:
        if pos < 0 or need < 0 or pos + need > n:
            raise ScelError(f"truncated scel file at {pos:#x} (need {need} bytes)")

    def text(start: int, end: int) -> str:
        return data[start:end].decode("utf-16-le", "ignore").split("\x00", 1)[0].strip()

    groups, words_total = struct.unpack_from("<II", data, 0x120)
    if groups > 5_000_000:
        raise ScelError(f"unreasonable group count: {groups}")
    info = {
        "title": text(0x130, 0x338),
        "category": text(0x338, 0x540),
        "description": text(0x540, 0xD40),
        "declared_words": words_total,
    }

    pos = 0x1540
    require(pos, 4)
    (count,) = struct.unpack_from("<I", data, pos)
    pos += 4
    if count > 10_000:
        raise ScelError(f"unreasonable pinyin table count: {count}")
    table: dict[int, str] = {}
    for _ in range(count):
        require(pos, 4)
        idx, length = struct.unpack_from("<HH", data, pos)
        pos += 4
        if length > 256:
            raise ScelError(f"unreasonable pinyin length {length} at {pos:#x}")
        require(pos, length)
        table[idx] = data[pos:pos + length].decode("utf-16-le", "ignore")
        pos += length

    entries: list[tuple[str, list[str], int]] = []
    for _ in range(groups):
        require(pos, 4)
        same, plen = struct.unpack_from("<HH", data, pos)
        pos += 4
        if plen % 2 or plen > 2048 or same > 10_000:
            raise ScelError(f"corrupt pinyin group at {pos:#x}")
        require(pos, plen)
        idxs = struct.unpack_from(f"<{plen // 2}H", data, pos)
        pos += plen
        pinyin = [table.get(i, "") for i in idxs]
        for _ in range(same):
            require(pos, 2)
            (wlen,) = struct.unpack_from("<H", data, pos)
            pos += 2
            if wlen > 2048:
                raise ScelError(f"unreasonable word length {wlen} at {pos:#x}")
            require(pos, wlen)
            word = data[pos:pos + wlen].decode("utf-16-le", "ignore")
            pos += wlen
            require(pos, 2)
            (elen,) = struct.unpack_from("<H", data, pos)
            pos += 2
            if elen > 65536:
                raise ScelError(f"unreasonable ext length {elen} at {pos:#x}")
            require(pos, elen)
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
                data = resp.read(MAX_DOWNLOAD_BYTES + 1)
                if len(data) > MAX_DOWNLOAD_BYTES:
                    raise RuntimeError(f"response exceeds {MAX_DOWNLOAD_BYTES} bytes")
                return data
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
    return max(100, base - 2 * max(seen_days, 0))


def fetch_sources(sources: list[dict]) -> list[tuple[dict, bytes]]:
    """Download every source; sources that fail are skipped with a warning."""
    out = []
    for src in sources:
        url = SOGOU_URL.format(id=src["id"], name=urllib.parse.quote(src["name"]))
        try:
            out.append((src, fetch(url)))
        except Exception as exc:
            print(f"warning: source {src['id']} {src['name']}: {exc}", file=sys.stderr)
    return out


def upstream_fingerprint(downloads: list[tuple[dict, bytes]], extra: list[str]) -> dict[str, str]:
    fp = {f"sogou:{src['id']}": hashlib.sha256(data).hexdigest() for src, data in downloads}
    for item in extra:
        key, _, value = item.partition("=")
        if key and value:
            fp[key] = value
    return fp


def load_json(path: str | None) -> dict:
    if path and Path(path).is_file():
        try:
            data = json.loads(Path(path).read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except (OSError, json.JSONDecodeError) as exc:
            print(f"warning: ignoring unreadable JSON {path}: {exc}", file=sys.stderr)
    return {}


def parse_date(value: object, fallback: dt.date) -> dt.date:
    if isinstance(value, str):
        try:
            return dt.date.fromisoformat(value)
        except ValueError:
            pass
    return fallback


def set_output(name: str, value: str) -> None:
    target = os.environ.get("GITHUB_OUTPUT")
    if target:
        with open(target, "a", encoding="utf-8") as f:
            f.write(f"{name}={value}\n")


def check(args: argparse.Namespace) -> int:
    sources = json.loads(Path(args.sources).read_text(encoding="utf-8"))["sources"]
    previous = load_json(args.previous_manifest)
    reasons = []
    if args.force:
        reasons.append("forced")
    if not previous:
        reasons.append("no previous release")
    downloads = fetch_sources(sources)
    if not downloads:
        print("warning: no source could be downloaded; trying again next time", file=sys.stderr)
    else:
        fingerprint = upstream_fingerprint(downloads, args.upstream)
        old = previous.get("upstream", {})
        changed = sorted(k for k in fingerprint.keys() | old.keys() if fingerprint.get(k) != old.get(k))
        if changed:
            reasons.append("upstream changed: " + ", ".join(changed))
    try:
        built = dt.datetime.fromisoformat(previous["generated_at"])
        if dt.datetime.now(dt.timezone.utc) - built > dt.timedelta(days=args.rebuild_after_days):
            reasons.append(f"older than {args.rebuild_after_days} days")
    except (KeyError, ValueError, TypeError):
        pass
    if reasons and (downloads or not previous):
        print("rebuild: " + "; ".join(reasons))
        set_output("changed", "true")
    else:
        print("upstream unchanged, nothing to do")
        set_output("changed", "false")
    return 0


def build(args: argparse.Namespace) -> int:
    today = dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date()
    sources = json.loads(Path(args.sources).read_text(encoding="utf-8"))["sources"]
    downloads = fetch_sources(sources)

    state: dict[str, dict] = {}
    if args.state and Path(args.state).is_file():
        loaded_words = load_json(args.state).get("words", {})
        if isinstance(loaded_words, dict):
            state = {k: v for k, v in loaded_words.items() if isinstance(k, str) and isinstance(v, dict)}
        print(f"previous state: {len(state)} words")

    fetched = 0
    parsed = []
    for src, data in downloads:
        try:
            info, entries = parse_scel(data)
        except Exception as exc:
            print(f"warning: source {src['id']} {src['name']}: {exc}", file=sys.stderr)
            continue
        fetched += 1
        parsed.append((src, data))
        kept = 0
        for word, pinyin, freq in entries:
            if not valid_entry(word, pinyin):
                continue
            item = state.setdefault(word, {
                "pinyin": " ".join(pinyin), "freq": freq,
                "first_seen": today.isoformat(),
                "last_seen": today.isoformat(),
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
    cleaned_state: dict[str, dict] = {}
    for w, v in state.items():
        if not isinstance(v.get("pinyin"), str):
            continue
        last_seen = parse_date(v.get("last_seen"), today)
        if last_seen >= cutoff:
            v["last_seen"] = last_seen.isoformat()
            cleaned_state[w] = v
    state = cleaned_state

    excluded: set[str] = set()
    if args.exclude_dir:
        excluded = load_main_dictionary_words(Path(args.exclude_dir))
        print(f"main dictionary words: {len(excluded)}")

    rows = []
    for word, v in state.items():
        if word in excluded:
            continue
        age = (today - parse_date(v.get("last_seen"), today)).days
        rows.append((word, v["pinyin"], weight_for(int(v.get("freq", 0)), age)))
    rows.sort(key=lambda r: (-r[2], r[1], r[0]))
    rows = rows[: args.max_words]

    body = "".join(f"{w}\t{p}\t{wt}\n" for w, p, wt in rows)
    digest = hashlib.sha256(body.encode("utf-8")).hexdigest()

    previous = load_json(args.previous_manifest)
    if previous.get("content_sha256") == digest and isinstance(previous.get("version"), str):
        version = previous["version"]
        print(f"content unchanged, keeping version {version}")
    else:
        version = today.strftime("%Y.%m.%d")
        prev_ver = str(previous.get("version", ""))
        if prev_ver == version or prev_ver.startswith(version + "."):
            suffix = prev_ver[len(version):].lstrip(".") or "0"
            n = int(suffix) if suffix.isdigit() else 0
            version = f"{version}.{n + 1}"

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
        "upstream": upstream_fingerprint(parsed, args.upstream),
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
    p.add_argument("--upstream", action="append", default=[], metavar="KEY=VALUE",
                   help="extra upstream version to record, e.g. wanxiang=v13.0.0")
    p.add_argument("--check", action="store_true",
                   help="only report whether upstream changed (GitHub output 'changed')")
    p.add_argument("--force", action="store_true", help="with --check: always rebuild")
    p.add_argument("--rebuild-after-days", type=int, default=7,
                   help="with --check: rebuild anyway after this many days so old words age out")
    args = p.parse_args()
    return check(args) if args.check else build(args)


if __name__ == "__main__":
    sys.exit(main())
