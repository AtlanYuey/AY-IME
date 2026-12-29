#!/usr/bin/env python3
"""Lists small Chinese language models that could take the place of the one in data/sense/model.json.

    look.py [--since 2026-12-29]

Asks huggingface.co for language models of 5 to 250 million parameters that have to do with Chinese, first
the ones whose license allows us to hand them on. What is worth a try is then compared by docs/SENSE.md.
"""
import argparse
import json
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

FREE = {"apache-2.0", "mit", "bsd-2-clause", "bsd-3-clause", "cc0-1.0", "cc-by-4.0", "unlicense", "mpl-2.0"}
SEARCHES = [{"filter": "zh"}, {"filter": "zh,input-method"}, {"search": "pinyin"}, {"search": "ime zh"}, {"search": "chinese gpt"},
            {"search": "chinese tiny"}, {"search": "minimind"}, {"search": "zh 100M"}, {"search": "keyboard chinese"}]
FIELDS = ("safetensors", "gguf", "tags", "downloads", "createdAt", "lastModified", "pipeline_tag", "siblings")


def ask(**what):
    pairs = list({"limit": 500, **what}.items()) + [("expand[]", x) for x in FIELDS]
    with urllib.request.urlopen("https://huggingface.co/api/models?" + urllib.parse.urlencode(pairs), timeout=60) as answer:
        return json.load(answer)


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("--since", default="", help="only models that changed since this day")
    since = options.parse_args().since
    found, closed = {}, {}
    jobs = [{"sort": order, **search} for search in SEARCHES for order in ("downloads", "lastModified")]
    with ThreadPoolExecutor(4) as pool:
        for models in pool.map(lambda job: ask(**job), jobs):
            for m in models:
                tags = m.get("tags") or []
                size = (m.get("safetensors") or {}).get("total") or (m.get("gguf") or {}).get("total") or 0
                if m.get("pipeline_tag") not in (None, "text-generation") or size > 250e6 or 0 < size < 5e6:
                    continue
                # Without a size it is only of interest when it says that it is for input methods.
                if not size and not {"input-method", "ime", "pinyin"} & set(tags):
                    continue
                if (m.get("lastModified") or "")[:10] < since:
                    continue
                license_ = next((t[8:] for t in tags if t.startswith("license:")), "none")
                (found if license_ in FREE else closed)[m["id"]] = (size, license_, m)
    for title, models in (("may be used", found), ("may not: license", closed)):
        print(f"== {title}: {len(models)}\nmodel\tmillion parameters\tlicense\tdownloads\tcreated\tchanged")
        for name, (size, license_, m) in sorted(models.items(), key=lambda x: -(x[1][2].get("downloads") or 0)):
            print(name, round(size / 1e6) or "?", license_, m.get("downloads", 0), (m.get("createdAt") or "")[:10],
                  (m.get("lastModified") or "")[:10], sep="\t")


if __name__ == "__main__":
    main()
