#!/usr/bin/env bash
# Downloads what data/sense/model.json names and checks it.
#   fetch.sh model <file.gguf>     the model
#   fetch.sh runtime <folder>      the source of llama.cpp, unpacked into the folder
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PY="$(command -v python3 || command -v python)"
value() { "$PY" -c 'import json,sys
v = json.load(open(sys.argv[1], encoding="utf-8"))
for key in sys.argv[2].split("."): v = v[key]
print(v)' "$ROOT/data/sense/model.json" "$1" | tr -d '\r'; }

get() {   # <where in model.json> <file>
  local prefix="$1" file="$2"
  curl -fsSL --retry 5 --retry-delay 3 -o "$file.part" "$(value "${prefix}url")"
  "$PY" - "$file.part" "$(value "${prefix}size")" "$(value "${prefix}sha256")" <<'PYEOF'
import hashlib, os, sys
path, size, wanted = sys.argv[1], int(sys.argv[2]), sys.argv[3].lower()
found = hashlib.sha256()
with open(path, "rb") as f:
    while part := f.read(1 << 20):
        found.update(part)
if os.path.getsize(path) != size or found.hexdigest() != wanted:
    raise SystemExit(f"{path} is not the file that model.json names: {os.path.getsize(path)} bytes, sha256 {found.hexdigest()}")
PYEOF
  mv "$file.part" "$file"
}

case "${1:-}" in
  model)
    mkdir -p "$(dirname "$2")"
    get "" "$2"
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
