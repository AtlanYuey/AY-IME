#!/usr/bin/env bash
# Collects the Rime data shipped inside the app:
#   - 万象拼音 base package (latest release of amzxyz/rime-wanxiang)
#   - its language model, made smaller, and our script that tells it what the next word follows on
#   - today's AY hot-word dictionary (release "hotwords" of this repository)
#   - AtlanYuey Sans SC and AtlanYuey Sans R SC (variable fonts), placed in the keyboard extension
#   - what the keyboard needs to look ahead (next words, letter statistics), made from the dictionaries
#   - license texts shown in the app
#   - the small language model that reads the text in front of the caret (data/sense/model.json)
# Output: ios/App/Resources/RimeShared (+ Legal files), ios/Keyboard/Fonts, ios/Keyboard/Predict and
# ios/Keyboard/Sense, ignored by git.
# Needs: gh (authenticated via GH_TOKEN in CI), curl, unzip, a C++ compiler.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
IOS_DIR="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$IOS_DIR/.." && pwd)"
OUT="$IOS_DIR/App/Resources/RimeShared"
WORK="${WORK:-$IOS_DIR/Vendor/data-build}"
REPO="${GITHUB_REPOSITORY:-AtlanYuey/AY-IME}"

rm -rf "$WORK" "$OUT"
mkdir -p "$WORK" "$OUT"

echo "==> 万象拼音"
gh release download -R amzxyz/rime-wanxiang -p 'rime-wanxiang-base.zip' -D "$WORK"
unzip -q "$WORK/rime-wanxiang-base.zip" -d "$WORK/wanxiang"
# The archive may wrap everything in one folder.
SRC="$WORK/wanxiang"
if [[ ! -f "$SRC/wanxiang.schema.yaml" ]]; then
  SRC="$(dirname "$(find "$WORK/wanxiang" -name wanxiang.schema.yaml -print -quit)")"
fi
cp -R "$SRC/." "$OUT/"
# Desktop front-end configs and docs are not used on iOS.
rm -f "$OUT"/weasel*.yaml "$OUT"/squirrel*.yaml "$OUT"/*.md "$OUT"/*.png "$OUT"/*.gram
rm -rf "$OUT"/.github "$OUT"/custom "$OUT"/简纯+.trime.yaml 2>/dev/null || true

echo "==> language model"
cp "$ROOT"/data/rime/lua/*.lua "$OUT/lua/"
cp "$ROOT"/data/rime/*.txt "$ROOT"/data/rime/*.bin "$OUT/"
curl -fsSL --retry 3 -o "$WORK/full.gram" \
  "https://github.com/amzxyz/RIME-LMDG/releases/download/LTS/wanxiang-lts-zh-hans.gram"
curl -fsSL --retry 3 -o "$WORK/darts.h" "https://raw.githubusercontent.com/rime/librime/1.18.0/include/darts.h"
c++ -std=c++17 -O2 -pthread -I"$WORK" -o "$WORK/trim" "$ROOT/tools/grammar/trim.cpp"
"$WORK/trim" "$WORK/full.gram" "$OUT/wanxiang-lts-zh-hans.gram"
rm -f "$WORK/full.gram"

echo "==> next words and letter statistics"
rm -rf "$IOS_DIR/Keyboard/Predict"
python3 "$ROOT/tools/predict/build_predict.py" "$OUT" "$IOS_DIR/Keyboard/Predict"
cp "$ROOT/data/rime/ay_faces.txt" "$ROOT"/data/latin/es_* "$IOS_DIR/Keyboard/Predict/"

echo "==> AY hot words"
base="https://github.com/$REPO/releases/download/hotwords"
curl -fsSL --retry 3 -o "$OUT/ay_hotwords.dict.yaml" "$base/ay_hotwords.dict.yaml"
curl -fsSL --retry 3 -o "$OUT/ay_hotwords.manifest.json" "$base/manifest.json"
python3 - "$OUT/ay_hotwords.dict.yaml" "$OUT/ay_hotwords.manifest.json" <<'PYEOF'
import hashlib, json, sys
dict_path, manifest_path = sys.argv[1], sys.argv[2]
m = json.load(open(manifest_path, encoding="utf-8"))
raw = open(dict_path, "rb").read()
got_sha = hashlib.sha256(raw).hexdigest()
if len(raw) != int(m["size"]) or got_sha != str(m["sha256"]).lower():
    raise SystemExit(f"hotwords integrity mismatch: size={len(raw)} vs {m['size']}, sha={got_sha} vs {m['sha256']}")
PYEOF

echo "==> version stamp"
wx_version="$(cat "$OUT/version.txt" 2>/dev/null | tr -d '\r\n' || echo unknown)"
hot_version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$OUT/ay_hotwords.manifest.json")"
data_hash="$(cd "$OUT" && find . -type f ! -name ay_data_version.txt -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-12)"
echo "wx-${wx_version:-unknown}+hot-$hot_version+$data_hash" > "$OUT/ay_data_version.txt"
cat "$OUT/ay_data_version.txt"

echo "==> legal"
mkdir -p "$IOS_DIR/App/Resources/Legal"
cp "$ROOT/LICENSE" "$IOS_DIR/App/Resources/Legal/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$IOS_DIR/App/Resources/Legal/THIRD_PARTY_NOTICES.md"
cat "$ROOT/data/ai/NOTICE" "$ROOT/data/ai/LICENSE" "$ROOT/data/ai/icons/LICENSE.txt" \
  > "$IOS_DIR/App/Resources/Legal/AI-Catalog-LICENSE.txt"
cp "$ROOT/data/sense/LICENSE.txt" "$IOS_DIR/App/Resources/Legal/Sense-LICENSE.txt"

echo "==> small language model"
rm -rf "$IOS_DIR/Keyboard/Sense"
bash "$ROOT/tools/sense/fetch.sh" model "$IOS_DIR/Keyboard/Sense/model.gguf"

echo "==> AtlanYuey Sans"
FONT_VERSION="1.0"
FONTS="$IOS_DIR/Keyboard/Fonts"
rm -rf "$FONTS"
mkdir -p "$FONTS"
for package in AtlanYuey-Sans-SC AtlanYuey-Sans-R-SC; do
  curl -fsSL --retry 3 -o "$WORK/$package.zip" \
    "https://github.com/AtlanYuey/AY-Fonts/releases/download/v$FONT_VERSION/$package-$FONT_VERSION.zip"
  unzip -q "$WORK/$package.zip" "*/variable/*" "*/OFL.txt" -d "$WORK/fonts"
  cp "$WORK/fonts/$package-$FONT_VERSION/variable/${package//-/}Variable.ttf" "$FONTS/"
  cp "$WORK/fonts/$package-$FONT_VERSION/OFL.txt" "$IOS_DIR/App/Resources/Legal/AtlanYueySans-OFL.txt"
done
ls -la "$FONTS"

du -sh "$OUT"
