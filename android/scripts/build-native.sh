#!/usr/bin/env bash
# Builds what the Android edition runs on, as static libraries: librime with its plugins (lua, octagram),
# and shared/sense with llama.cpp (the version named in data/sense/model.json).
#   build-native.sh [abi ...]      default: arm64-v8a x86_64
# Output: android/vendor/<abi>/{lib,include}, linked into one library by android/app/src/main/cpp.
# Everything comes from pinned upstream sources; android/patches lets librime read the language model right
# out of the package.
# Needs: ANDROID_HOME with the NDK named in versions.env, cmake, ninja, git, curl.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ANDROID_DIR="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$ANDROID_DIR/.." && pwd)"
source "$ROOT/versions.env"
NDK="${ANDROID_NDK:-$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION}"
WORK="${WORK:-$ANDROID_DIR/vendor/build}"
OUT="${OUT:-$ANDROID_DIR/vendor}"
SRC="$WORK/librime"
ABIS=("$@"); [[ ${#ABIS[@]} -gt 0 ]] || ABIS=(arm64-v8a x86_64)

log() { printf '\n==> %s\n' "$*"; }
mkdir -p "$WORK" "$OUT"

# ---------------------------------------------------------------- sources
if [[ ! -d "$SRC/.git" ]]; then
  log "Cloning librime $LIBRIME_VERSION"
  git clone -q --depth 1 --branch "$LIBRIME_VERSION" --recurse-submodules --shallow-submodules \
    https://github.com/rime/librime.git "$SRC"
fi
cd "$SRC"
for patch in "$ANDROID_DIR"/patches/librime-*.patch; do
  git apply --reverse --check "$patch" 2> /dev/null || git apply "$patch"
done
[[ -e deps/boost/boost/version.hpp ]] || { log "Fetching Boost headers"; ./install-boost.sh; }
plugin() {   # <name> <repository> <commit>
  [[ -d "plugins/$1" ]] && return
  git init -q "plugins/$1"
  git -C "plugins/$1" fetch -q --depth 1 "https://github.com/$2.git" "$3"
  git -C "plugins/$1" checkout -q FETCH_HEAD
}
plugin lua hchunhui/librime-lua "$LIBRIME_LUA"
plugin octagram lotem/librime-octagram "$LIBRIME_OCTAGRAM"
[[ -f plugins/lua/thirdparty/lua5.4/lua.h ]] || (cd plugins/lua && bash ./action-install.sh)
[[ -f "$WORK/llama/include/llama.h" ]] || bash "$ROOT/tools/sense/fetch.sh" runtime "$WORK/llama"

# ---------------------------------------------------------------- build
build_abi() {
  local abi="$1" prefix="$WORK/prefix-$1" bdir="$WORK/cmake-$1" out="$OUT/$1"
  mkdir -p "$prefix/include" "$prefix/lib" "$out/lib" "$out/include"
  local common=(
    -G Ninja --log-level=WARNING
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake"
    -DANDROID_ABI="$abi" -DANDROID_PLATFORM="android-$ANDROID_MIN_SDK" -DANDROID_STL=c++_static
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_PREFIX_PATH="$prefix" -DCMAKE_FIND_ROOT_PATH="$prefix"
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DCMAKE_C_FLAGS="-I$prefix/include -ffunction-sections -fdata-sections"
    -DCMAKE_CXX_FLAGS="-I$prefix/include -ffunction-sections -fdata-sections"
  )
  build() { cmake --build "$bdir/$1" --target "$2" -- --quiet; }

  log "[$abi] leveldb, marisa-trie, yaml-cpp, opencc"
  cmake -S deps/leveldb -B "$bdir/leveldb" "${common[@]}" -DLEVELDB_BUILD_BENCHMARKS=OFF -DLEVELDB_BUILD_TESTS=OFF
  build leveldb install
  cmake -S deps/marisa-trie -B "$bdir/marisa" "${common[@]}" -DBUILD_TESTING=OFF -DENABLE_TOOLS=OFF
  build marisa install
  cmake -S deps/yaml-cpp -B "$bdir/yaml-cpp" "${common[@]}" \
    -DYAML_CPP_BUILD_CONTRIB=OFF -DYAML_CPP_BUILD_TESTS=OFF -DYAML_CPP_BUILD_TOOLS=OFF
  build yaml-cpp install
  cmake -S deps/opencc -B "$bdir/opencc" "${common[@]}" \
    -DOPENCC_BUILD_DATA=OFF -DOPENCC_BUILD_TOOLS=OFF -DUSE_SYSTEM_MARISA=ON \
    -DENABLE_GTEST=OFF -DENABLE_BENCHMARK=OFF -DBUILD_DOCUMENTATION=OFF \
    -DBUILD_PYTHON=OFF -DBUILD_OPENCC_JIEBA_PLUGIN=OFF
  build opencc libopencc
  mkdir -p "$prefix/include/opencc"
  cp deps/opencc/src/*.h deps/opencc/src/*.hpp "$prefix/include/opencc/" 2>/dev/null || true
  find "$bdir/opencc" -name opencc_config.h -exec cp {} "$prefix/include/opencc/" \;
  find "$bdir/opencc" -name 'libopencc*.a' -exec cp {} "$prefix/lib/libopencc.a" \;

  log "[$abi] librime"
  cmake -S . -B "$bdir/librime" "${common[@]}" \
    -DBUILD_STATIC=ON -DBUILD_TEST=OFF -DBUILD_DATA=OFF -DBUILD_SAMPLE=OFF \
    -DENABLE_LOGGING=ON -DENABLE_EXTERNAL_PLUGINS=OFF \
    -DBOOST_ROOT="$SRC/deps/boost" -DBoost_NO_SYSTEM_PATHS=ON
  build librime rime-static

  log "[$abi] the small language model"
  # Every 64-bit phone of the last years multiplies with dotprod; the app asks the processor first.
  local arch=(); [[ "$abi" == arm64-v8a ]] && arch=(-DGGML_CPU_ARM_ARCH=armv8.2-a+dotprod+fp16)
  cmake -S "$ROOT/shared/sense" -B "$bdir/sense" "${common[@]}" -DLLAMA_DIR="$WORK/llama" "${arch[@]}"
  build sense ay_sense

  rm -f "$out"/lib/*.a
  cp "$(find "$bdir/librime" -name librime.a -print -quit)" "$prefix"/lib/lib{leveldb,marisa,opencc}.a "$out/lib/"
  cp "$(find "$prefix/lib" -name 'libyaml-cpp*.a' -print -quit)" "$out/lib/libyaml-cpp.a"
  find "$bdir/sense" -name '*.a' -exec cp {} "$out/lib/" \;
  cp src/rime_api.h src/rime_api_deprecated.h src/rime_api_stdbool.h src/rime_levers_api.h "$ROOT/shared/sense/sense.h" "$out/include/"
  du -sh "$out"; ls "$out/lib"
}
for abi in "${ABIS[@]}"; do build_abi "$abi"; done

{
  echo "librime $LIBRIME_VERSION"
  for d in plugins/*/; do echo "$(basename "$d") $(git -C "$d" rev-parse --short HEAD)"; done
} | tee "$OUT/version.txt"
