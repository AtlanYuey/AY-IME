#!/usr/bin/env bash
# Collects the Rime data shipped inside the app:
#   - 万象拼音 base package (latest release of amzxyz/rime-wanxiang)
#   - its language model, made smaller, and our script that tells it what the next word follows on
#   - today's AY words: hot words, games and other topics (release "hotwords" of this repository)
#   - AtlanYuey Sans SC and AtlanYuey Sans R SC (variable fonts), placed in the keyboard extension
#   - what the keyboard needs to look ahead (next words, letter statistics), made from the dictionaries
#   - license texts shown in the app
#   - the small language model that reads the text in front of the caret (data/sense/model.json)
# Output: ios/App/Resources/RimeShared (+ Legal files), ios/Keyboard/Fonts, ios/Keyboard/Predict and
# ios/Keyboard/Sense, ignored by git; android/scripts/prepare-data.sh names other folders (OUT, LEGAL,
# FONTS, PREDICT, SENSE).
# Needs: gh (authenticated via GH_TOKEN in CI), curl, unzip, a C++ compiler.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
IOS_DIR="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$IOS_DIR/.." && pwd)"
OUT="${OUT:-$IOS_DIR/App/Resources/RimeShared}"
LEGAL="${LEGAL:-$IOS_DIR/App/Resources/Legal}"
FONTS="${FONTS:-$IOS_DIR/Keyboard/Fonts}"
PREDICT="${PREDICT:-$IOS_DIR/Keyboard/Predict}"
SENSE="${SENSE:-$IOS_DIR/Keyboard/Sense}"
WORK="${WORK:-$IOS_DIR/Vendor/data-build}"
REPO="${GITHUB_REPOSITORY:-AtlanYuey/AY-IME}"
source "$ROOT/versions.env"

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
# 万象's examples of custom phrases go in front of everything: 吧 for "b", a whole poem for "jys".
awk -F'\t' '$2 != "b" && $2 != "jys" && $2 != "xgsj"' "$OUT/custom_phrase.dict.yaml" > "$WORK/phrases"
mv "$WORK/phrases" "$OUT/custom_phrase.dict.yaml"
# librime 1.19 writes a broken table for a dictionary with a single entry: 哈哈哈哈哈 gets company.
printf '哈\\6\thhhhhh\t5\n' >> "$OUT/custom_phrase.dict.yaml"
cp "$ROOT"/data/rime/lua/*.lua "$OUT/lua/"
cp "$ROOT"/data/rime/*.txt "$ROOT"/data/rime/*.bin "$OUT/"
curl -fsSL --retry 3 -o "$WORK/full.gram" \
  "https://github.com/amzxyz/RIME-LMDG/releases/download/LTS/wanxiang-lts-zh-hans.gram"
curl -fsSL --retry 3 -o "$WORK/darts.h" "https://raw.githubusercontent.com/rime/librime/$LIBRIME_VERSION/include/darts.h"
c++ -std=c++17 -O2 -pthread -I"$WORK" -o "$WORK/trim" "$ROOT/tools/grammar/trim.cpp"
"$WORK/trim" "$WORK/full.gram" "$OUT/wanxiang-lts-zh-hans.gram"
rm -f "$WORK/full.gram"

echo "==> next words and letter statistics"
rm -rf "$PREDICT"
python3 "$ROOT/tools/predict/build_predict.py" "$OUT" "$PREDICT"
cp "$ROOT/data/rime/ay_faces.txt" "$ROOT"/data/latin/es_* "$PREDICT/"

echo "==> AY words: hot words, games and other topics"
hot_version="$(python3 "$ROOT/tools/hotwords/fetch_words.py" "$OUT" "$REPO")"

echo "==> version stamp"
wx_version="$(cat "$OUT/version.txt" 2>/dev/null | tr -d '\r\n' || echo unknown)"
data_hash="$(cd "$OUT" && find . -type f ! -name ay_data_version.txt -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-12)"
echo "wx-${wx_version:-unknown}+hot-$hot_version+$data_hash" > "$OUT/ay_data_version.txt"
cat "$OUT/ay_data_version.txt"

echo "==> legal"
mkdir -p "$LEGAL"
cp "$ROOT/LICENSE" "$LEGAL/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$LEGAL/THIRD_PARTY_NOTICES.md"
cat "$ROOT/data/ai/NOTICE" "$ROOT/data/ai/LICENSE" "$ROOT/data/ai/icons/LICENSE.txt" \
  > "$LEGAL/AI-Catalog-LICENSE.txt"
cp "$ROOT/data/sense/LICENSE.txt" "$LEGAL/Sense-LICENSE.txt"

echo "==> small language model"
rm -rf "$SENSE"
bash "$ROOT/tools/sense/fetch.sh" model "$SENSE/model.gguf"

echo "==> AtlanYuey Sans"
rm -rf "$FONTS"
mkdir -p "$FONTS"
for package in AtlanYuey-Sans-SC AtlanYuey-Sans-R-SC; do
  curl -fsSL --retry 3 -o "$WORK/$package.zip" \
    "https://github.com/AtlanYuey/AY-Fonts/releases/download/v$FONT_VERSION/$package-$FONT_VERSION.zip"
  unzip -q "$WORK/$package.zip" "*/variable/*" "*/OFL.txt" -d "$WORK/fonts"
  cp "$WORK/fonts/$package-$FONT_VERSION/variable/${package//-/}Variable.ttf" "$FONTS/"
  cp "$WORK/fonts/$package-$FONT_VERSION/OFL.txt" "$LEGAL/AtlanYueySans-OFL.txt"
done
ls -la "$FONTS"

du -sh "$OUT"
