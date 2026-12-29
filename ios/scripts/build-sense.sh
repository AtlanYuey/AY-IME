#!/usr/bin/env bash
# Builds shared/sense and llama.cpp (the version named in data/sense/model.json, unmodified) as a
# static xcframework for iOS.
# Output: ios/Vendor/AYSense.xcframework  (device arm64 + simulator arm64)
set -euo pipefail

IOS_MIN="${IOS_MIN:-17.0}"
HERE="$(cd "$(dirname "$0")" && pwd)"
IOS_DIR="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$IOS_DIR/.." && pwd)"
WORK="${WORK:-$IOS_DIR/Vendor/sense-build}"
OUT="${OUT:-$IOS_DIR/Vendor}"

mkdir -p "$WORK" "$OUT"
[[ -f "$WORK/llama/include/llama.h" ]] || bash "$ROOT/tools/sense/fetch.sh" runtime "$WORK/llama"

build_platform() {
  local sdk="$1" bdir="$WORK/cmake-$1" outdir="$WORK/out-$1"
  # Every iPhone since the 11 multiplies with dotprod; KeyboardSense.swift asks the processor first.
  cmake -S "$ROOT/shared/sense" -B "$bdir" -G Ninja -DLLAMA_DIR="$WORK/llama" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN" -DCMAKE_BUILD_TYPE=Release -DCMAKE_MACOSX_BUNDLE=OFF \
    -DGGML_CPU_ARM_ARCH=armv8.2-a+dotprod+fp16
  cmake --build "$bdir" --target ay_sense
  mkdir -p "$outdir/include/AYSense"
  libtool -static -no_warning_for_no_symbols -o "$outdir/libAYSense.a" $(find "$bdir" -name '*.a')
  cp "$ROOT/shared/sense/sense.h" "$outdir/include/AYSense/"
  # In a folder of its own: CRime has a module.modulemap, too, and Xcode puts both into one place.
  cat > "$outdir/include/AYSense/module.modulemap" <<'EOF'
module AYSense {
  header "sense.h"
  export *
}
EOF
}

build_platform iphoneos
build_platform iphonesimulator

rm -rf "$OUT/AYSense.xcframework"
xcodebuild -create-xcframework \
  -library "$WORK/out-iphoneos/libAYSense.a" -headers "$WORK/out-iphoneos/include" \
  -library "$WORK/out-iphonesimulator/libAYSense.a" -headers "$WORK/out-iphonesimulator/include" \
  -output "$OUT/AYSense.xcframework"
du -sh "$OUT/AYSense.xcframework"
