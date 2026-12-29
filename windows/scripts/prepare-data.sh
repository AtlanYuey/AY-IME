#!/usr/bin/env bash
# Collects what the Windows edition ships besides the binaries:
#   data/   万象拼音 base package + today's AY hot words + version stamp + the small language model
#   fonts/  AtlanYuey Sans SC and AtlanYuey Sans R SC (variable, unmodified, with their license)
#   legal/  LICENSE and THIRD_PARTY_NOTICES.md
# Usage: prepare-data.sh [stage-dir]   (default: windows/build/stage)
# Needs: gh (GH_TOKEN in CI), curl, python.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WIN_DIR="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$WIN_DIR/.." && pwd)"
STAGE="${1:-$WIN_DIR/build/stage}"
WORK="${WORK:-$WIN_DIR/build/data-work}"
REPO="${GITHUB_REPOSITORY:-AtlanYuey/AY-IME}"
PY="$(command -v python || command -v python3)"
FONT_VERSION="1.0"
FONT_BASE="https://github.com/AtlanYuey/AY-Fonts/releases/download/v$FONT_VERSION"

unzip_to() { "$PY" -m zipfile -e "$1" "$2"; }

rm -rf "$WORK" "$STAGE/data" "$STAGE/fonts" "$STAGE/legal"
mkdir -p "$WORK" "$STAGE/data" "$STAGE/fonts" "$STAGE/legal"
DATA="$STAGE/data"

echo "==> 万象拼音"
gh release download -R amzxyz/rime-wanxiang -p 'rime-wanxiang-base.zip' -D "$WORK"
unzip_to "$WORK/rime-wanxiang-base.zip" "$WORK/wanxiang"
SRC="$WORK/wanxiang"
if [[ ! -f "$SRC/wanxiang.schema.yaml" ]]; then
  SRC="$(dirname "$(find "$WORK/wanxiang" -name wanxiang.schema.yaml -print -quit)")"
fi
cp -R "$SRC/." "$DATA/"
# Other front ends' configs, docs and samples are not used.
rm -f "$DATA"/weasel*.yaml "$DATA"/squirrel*.yaml "$DATA"/*.trime.yaml "$DATA"/*.md "$DATA"/*.png
rm -rf "$DATA"/.github "$DATA"/custom 2>/dev/null || true
cp "$ROOT"/data/rime/lua/*.lua "$DATA/lua/"
cp "$ROOT"/data/rime/*.txt "$ROOT"/data/rime/*.bin "$ROOT"/data/latin/es_words.tsv "$ROOT"/data/latin/es_next.tsv "$DATA/"

echo "==> AY hot words"
base="https://github.com/$REPO/releases/download/hotwords"
curl -fsSL --retry 3 -o "$DATA/ay_hotwords.dict.yaml" "$base/ay_hotwords.dict.yaml"
curl -fsSL --retry 3 -o "$DATA/ay_hotwords.manifest.json" "$base/manifest.json"
"$PY" - "$DATA/ay_hotwords.dict.yaml" "$DATA/ay_hotwords.manifest.json" <<'PYEOF'
import hashlib, json, sys
dict_path, manifest_path = sys.argv[1], sys.argv[2]
m = json.load(open(manifest_path, encoding="utf-8"))
raw = open(dict_path, "rb").read()
got_sha = hashlib.sha256(raw).hexdigest()
if len(raw) != int(m["size"]) or got_sha != str(m["sha256"]).lower():
    raise SystemExit(f"hotwords integrity mismatch: size={len(raw)} vs {m['size']}, sha={got_sha} vs {m['sha256']}")
PYEOF

echo "==> version stamp"
wx_version="$(cat "$DATA/version.txt" 2>/dev/null | tr -d '\r\n' || echo unknown)"
hot_version="$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$DATA/ay_hotwords.manifest.json")"
data_hash="$("$PY" - "$DATA" <<'PYEOF'
import hashlib, os, sys
root = sys.argv[1]
h = hashlib.sha256()
for dirpath, dirs, files in os.walk(root):
    dirs.sort()
    for name in sorted(files):
        path = os.path.join(dirpath, name)
        rel = os.path.relpath(path, root).replace(os.sep, "/")
        if rel == "ay_data_version.txt":
            continue
        h.update(rel.encode() + b"\0")
        with open(path, "rb") as f:
            h.update(hashlib.sha256(f.read()).digest())
print(h.hexdigest()[:12])
PYEOF
)"
echo "wx-${wx_version:-unknown}+hot-$hot_version+$data_hash" > "$DATA/ay_data_version.txt"
cat "$DATA/ay_data_version.txt"

echo "==> small language model"
bash "$ROOT/tools/sense/fetch.sh" model "$DATA/sense/model.gguf"

echo "==> AtlanYuey Sans"
for package in AtlanYuey-Sans-SC AtlanYuey-Sans-R-SC; do
  curl -fsSL --retry 3 -o "$WORK/$package.zip" "$FONT_BASE/$package-$FONT_VERSION.zip"
  unzip_to "$WORK/$package.zip" "$WORK/fonts"
  # One variable font per family: any weight from 100 to 900.
  cp "$WORK/fonts/$package-$FONT_VERSION/variable/${package//-/}Variable.ttf" "$STAGE/fonts/"
  cp "$WORK/fonts/$package-$FONT_VERSION/OFL.txt" "$STAGE/fonts/AtlanYueySans-OFL.txt"
done
ls -la "$STAGE/fonts"

echo "==> legal"
cp "$ROOT/LICENSE" "$STAGE/legal/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/legal/THIRD_PARTY_NOTICES.md"
cp "$ROOT/data/sense/LICENSE.txt" "$STAGE/legal/Sense-LICENSE.txt"

du -sh "$DATA" "$STAGE/fonts"
