#!/usr/bin/env bash
# Collects what the Android app carries besides its code, in android/data/assets (ignored by git):
#   rime/     万象拼音, its language model, our words and scripts      predict/  next words, letter statistics
#   fonts/    AtlanYuey Sans SC and AtlanYuey Sans R SC               sense/    the small language model
#   ai/       the services for AI translation                         legal/    licenses, shown in the app
# The same data as on iOS, collected by the same script.
# Needs: gh (authenticated via GH_TOKEN in CI), curl, unzip, shasum, python3, a C++ compiler.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ASSETS="$ROOT/android/data/assets"
WORK="${WORK:-$ROOT/android/data/build}"
mkdir -p "$ASSETS"

OUT="$ASSETS/rime" PREDICT="$ASSETS/predict" FONTS="$ASSETS/fonts" SENSE="$ASSETS/sense" LEGAL="$ASSETS/legal" \
  WORK="$WORK" bash "$ROOT/ios/scripts/prepare-data.sh"
rm -rf "$WORK"

rm -rf "$ASSETS/ai"
mkdir -p "$ASSETS/ai"
cp "$ROOT/data/ai/catalog.json" "$ROOT"/data/ai/icons/*.png "$ASSETS/ai/"
du -sh "$ASSETS"/*
