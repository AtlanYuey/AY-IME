#!/usr/bin/env python3
"""A package with any version of 万象 must end up with the newest lists: random versions, build_words.changes, shared/words."""
import random
import subprocess
import tempfile
from pathlib import Path

from build_words import MAIN, changes, entries

WORDS = Path(__file__).parents[2] / "shared/words"
CALL = '#include "words.h"\nint main(int, char **a) { return ay_words_apply(a[1], a[2]) < 0; }\n'


def write(root: Path, lists: dict[str, dict[str, int]]) -> None:
    (root / "dicts").mkdir(parents=True)
    for name, words in lists.items():
        rows = "".join(f"{key}\t{weight}\n" for key, weight in words.items())
        (root / "dicts" / f"{name}.dict.yaml").write_text(f"---\nname: {name}\n...\n{rows}", encoding="utf-8")


def main() -> None:
    dice = random.Random(7)
    with tempfile.TemporaryDirectory() as folder:
        top = Path(folder)
        (top / "call.cpp").write_text(CALL)
        subprocess.run(["c++", "-std=c++20", f"-I{WORDS}", top / "call.cpp", WORDS / "words.cpp", "-o", top / "call"], check=True)
        lists = {name: {f"{chr(0x4E00 + i)}\tā": i for i in range(40)} for name in MAIN}
        roots: list[Path] = []
        previous = None
        for version in range(12):
            root = top / f"v{version}"
            write(root, lists)
            roots.append(root)
            # As the workflow does it: the oldest version, the last one, and what was known by then.
            text = changes(root, [roots[0], *roots[-2:-1]], root.name, previous)
            previous = top / "ay_main.txt"
            previous.write_bytes(text)
            for old in roots:
                user = top / f"user-{version}-{old.name}"
                user.mkdir()
                (user / "ay_main.txt").write_bytes(text)
                subprocess.run([top / "call", old, user], check=True)
                merged = top / f"merged-{version}-{old.name}"
                (merged / "dicts").mkdir(parents=True)
                for name in MAIN:
                    own = user / "dicts" / f"{name}.dict.yaml"
                    (merged / "dicts" / own.name).symlink_to(own if own.exists() else old / "dicts" / own.name)
                if entries(merged) != entries(root):
                    raise SystemExit(f"{old.name} with the changes is not {root.name}")
            for words in lists.values():
                for _ in range(4):
                    key = f"{chr(0x4E00 + dice.randrange(60))}\tā"
                    if key in words and dice.random() < 0.5:
                        del words[key]
                    else:
                        words[key] = dice.randrange(1000)
    print("changes: every older version becomes the newest one")


if __name__ == "__main__":
    main()
