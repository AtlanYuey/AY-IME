#!/usr/bin/env bash
# Downloads what data/sense/model.json names and checks it.
#   fetch.sh model <file.gguf>     the model; "from" and "convert" when it has to be converted first
#   fetch.sh runtime <folder>      the source of llama.cpp, unpacked into the folder
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PY="$(command -v python3 || command -v python)"
value() { "$PY" -c 'import json,sys
v = json.load(open(sys.argv[1], encoding="utf-8"))
for key in sys.argv[2].split("."): v = v[int(key)] if isinstance(v, list) else v.get(key, "")
print(len(v) if isinstance(v, list) else v)' "$ROOT/data/sense/model.json" "$1" | tr -d '\r'; }

check() {   # <where in model.json> <file>
  "$PY" - "$2" "$(value "${1}size")" "$(value "${1}sha256")" <<'PYEOF'
import hashlib, os, sys
path, size, wanted = sys.argv[1], int(sys.argv[2]), sys.argv[3].lower()
found = hashlib.sha256()
with open(path, "rb") as f:
    while part := f.read(1 << 20):
        found.update(part)
if os.path.getsize(path) != size or found.hexdigest() != wanted:
    raise SystemExit(f"{path} is not the file that model.json names: {os.path.getsize(path)} bytes, sha256 {found.hexdigest()}")
PYEOF
}

get() {   # <where in model.json> <file>
  curl -fsSL --retry 5 --retry-delay 3 -o "$2.part" "$(value "${1}url")"
  check "$1" "$2.part"
  mv "$2.part" "$2"
}

case "${1:-}" in
  model)
    mkdir -p "$(dirname "$2")"
    convert="$(value convert)"
    if [ -n "$convert" ]; then
      work="$2.from"
      mkdir -p "$work"
      for ((i = 0; i < $(value from); i++)); do get "from.$i." "$work/$(value "from.$i.file")"; done
      "$PY" "$ROOT/$convert" "$work" "$2.part" "$(value name)"
      check "" "$2.part"
      mv "$2.part" "$2"
      rm -r "$work"
    else
      get "" "$2"
    fi
    echo "$(value name): $2"
    ;;
  runtime)
    mkdir -p "$2"
    get runtime. "$2/runtime.tar.gz"
    folder="$(value runtime.folder)"
    tar -xzf "$2/runtime.tar.gz" -C "$2" --strip-components="$(tr -cd / <<<"$folder/" | wc -c | tr -d ' ')" "$folder"
    rm "$2/runtime.tar.gz"
    echo "llama.cpp: $2"
    ;;
  *) echo "fetch.sh model <file.gguf> | runtime <folder>" >&2; exit 2 ;;
esac
