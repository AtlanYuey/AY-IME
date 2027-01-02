#!/usr/bin/env python3
"""Put today's words (release "hotwords") into the data that ships with the apps.

    fetch_words.py <data folder> [owner/repo]

Writes ay_hot.dict.yaml, ay_topics.dict.yaml, ay_topics.bin and ay_main.txt, checked against the manifest, which
is kept as ay_words.json. Prints the version. Needs curl.
"""
import hashlib
import json
import subprocess
import sys
from pathlib import Path

FILES = {"ay_hot.dict.yaml", "ay_topics.dict.yaml", "ay_topics.bin", "ay_main.txt"}


def main() -> None:
    out = Path(sys.argv[1])
    repo = sys.argv[2] if len(sys.argv) > 2 else "AtlanYuey/AY-IME"
    base = f"https://github.com/{repo}/releases/download/hotwords/"

    def load(name: str) -> bytes:
        return subprocess.run(["curl", "-fsSL", "--retry", "3", base + name], check=True, stdout=subprocess.PIPE).stdout

    manifest = load("words.json")
    words = json.loads(manifest)
    if not FILES <= {f["file"] for f in words["files"]}:
        raise SystemExit("the manifest does not have every file")
    for item in words["files"]:
        if item["file"] not in FILES:   # for later versions
            continue
        data = load(item["file"])
        if len(data) != item["size"] or hashlib.sha256(data).hexdigest() != item["sha256"]:
            raise SystemExit(f"{item['file']} is not the one in the manifest")
        (out / item["file"]).write_bytes(data)
    (out / "ay_words.json").write_bytes(manifest)
    print(words["version"])


if __name__ == "__main__":
    main()
