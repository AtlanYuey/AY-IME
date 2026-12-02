#!/usr/bin/env bash
# Collects what the Windows edition ships besides the binaries:
#   data/   万象拼音 base package + today's AY hot words + version stamp
#   fonts/  HarmonyOS Sans SC (unmodified, with its license)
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
FONT_URL="https://developer.huawei.com/images/download/general/HarmonyOS-Sans.zip"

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

echo "==> 万象 grammar model"
# Sentence-level ranking for octagram (wanxiang.schema.yaml: grammar/language).
# librime looks for it in the user folder first, then in the shared data folder.
GRAM=wanxiang-lts-zh-hans.gram
if curl -fsSL --retry 3 -o "$DATA/$GRAM" "https://github.com/amzxyz/RIME-LMDG/releases/download/LTS/$GRAM" ||
   gh release download -R amzxyz/rime-wanxiang -p "$GRAM" -D "$DATA" --clobber; then
  ls -la "$DATA/$GRAM"
else
  rm -f "$DATA/$GRAM"
  echo "::warning::$GRAM could not be downloaded; candidates are ranked without the grammar model"
fi

echo "==> AY hot words"
base="https://github.com/$REPO/releases/download/hotwords"
curl -fsSL --retry 3 -o "$DATA/ay_hotwords.dict.yaml" "$base/ay_hotwords.dict.yaml"
curl -fsSL --retry 3 -o "$DATA/ay_hotwords.manifest.json" "$base/manifest.json"

echo "==> version stamp"
wx_version="$(cat "$DATA/version.txt" 2>/dev/null | tr -d '\r\n' || echo unknown)"
hot_version="$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$DATA/ay_hotwords.manifest.json")"
data_hash="$("$PY" - "$DATA" <<'PYEOF'
import hashlib, os, sys
root = sys.argv[1]
h = hashlib.sha256()
for dirpath, _, files in os.walk(root):
    for name in files:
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

echo "==> HarmonyOS Sans SC"
curl -fsSL --retry 3 -o "$WORK/HarmonyOS-Sans.zip" "$FONT_URL"
unzip_to "$WORK/HarmonyOS-Sans.zip" "$WORK/fonts"
found=0
for weight in Light Regular Medium Bold; do
  f="$(find "$WORK/fonts" -path '*__MACOSX*' -prune -o -type f -iname "HarmonyOS_Sans_SC_${weight}.ttf" -print -quit)"
  if [[ -n "$f" ]]; then cp "$f" "$STAGE/fonts/"; found=$((found + 1)); fi
done
lic="$(find "$WORK/fonts" -path '*__MACOSX*' -prune -o -type f -ipath '*HarmonyOS_Sans_SC/LICENSE*' -print -quit)"
[[ -z "$lic" ]] && lic="$(find "$WORK/fonts" -path '*__MACOSX*' -prune -o -type f -iname 'LICENSE*' -print -quit)"
if [[ -n "$lic" ]]; then
  ext="${lic##*.}"
  [[ "$ext" == "$lic" || ${#ext} -gt 4 ]] && ext=txt
  cp "$lic" "$STAGE/fonts/HarmonyOS_Sans_LICENSE.$ext"
fi
if [[ $found -eq 0 ]]; then
  echo "::warning::HarmonyOS Sans SC not found in the archive; the candidate window falls back to Microsoft YaHei UI"
  find "$WORK/fonts" -maxdepth 3 | head -40
fi
ls -la "$STAGE/fonts"

echo "==> legal"
cp "$ROOT/LICENSE" "$STAGE/legal/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/legal/THIRD_PARTY_NOTICES.md"

du -sh "$DATA" "$STAGE/fonts"
