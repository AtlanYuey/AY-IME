#!/usr/bin/env bash
# Build librime + plugins (lua, octagram) as a static xcframework for iOS.
# Output: ios/Vendor/CRime.xcframework  (device arm64 + simulator arm64)
#
# Everything is built from pinned upstream sources; nothing in librime is modified.
set -euo pipefail

IOS_MIN="${IOS_MIN:-17.0}"
HERE="$(cd "$(dirname "$0")" && pwd)"
IOS_DIR="$(cd "$HERE/.." && pwd)"
source "$IOS_DIR/../versions.env"
WORK="${WORK:-$IOS_DIR/Vendor/build}"
OUT="${OUT:-$IOS_DIR/Vendor}"
SRC="$WORK/librime"

log() { printf '\n==> %s\n' "$*"; }

mkdir -p "$WORK" "$OUT"

# ---------------------------------------------------------------- sources
if [[ ! -d "$SRC/.git" ]]; then
  log "Cloning librime $LIBRIME_VERSION"
  git clone --depth 1 --branch "$LIBRIME_VERSION" \
    --recurse-submodules --shallow-submodules \
    https://github.com/rime/librime.git "$SRC"
fi
cd "$SRC"

if [[ ! -e deps/boost/boost/version.hpp ]]; then
  log "Fetching Boost headers"
  ./install-boost.sh
fi

plugin() {   # <name> <repository> <commit>
  [[ -d "plugins/$1" ]] && return
  git init -q "plugins/$1"
  git -C "plugins/$1" fetch -q --depth 1 "https://github.com/$2.git" "$3"
  git -C "plugins/$1" checkout -q FETCH_HEAD
}
plugin lua hchunhui/librime-lua "$LIBRIME_LUA"
plugin octagram lotem/librime-octagram "$LIBRIME_OCTAGRAM"
if [[ -d plugins/lua && ! -f plugins/lua/thirdparty/lua5.4/lua.h ]]; then
  log "Fetching in-tree Lua for librime-lua"
  (cd plugins/lua && bash ./action-install.sh)
fi

{
  echo "librime $(git describe --tags --always)"
  for d in plugins/*/; do echo "$(basename "$d") $(git -C "$d" rev-parse --short HEAD)"; done
} > "$WORK/version-info.txt"
cat "$WORK/version-info.txt"

# ---------------------------------------------------------------- build
build_platform() {
  local sdk="$1"
  local prefix="$WORK/prefix-$sdk"
  local bdir="$WORK/cmake-$sdk"
  local outdir="$WORK/out-$sdk"
  mkdir -p "$prefix/include" "$prefix/lib" "$outdir/include"

  local common=(
    -G Ninja
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_OSX_SYSROOT="$sdk"
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN"
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$prefix"
    -DCMAKE_PREFIX_PATH="$prefix"
    -DCMAKE_FIND_ROOT_PATH="$prefix"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
    -DBUILD_SHARED_LIBS=OFF
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DCMAKE_MACOSX_BUNDLE=OFF
    -DCMAKE_C_FLAGS="-DLUA_USE_IOS -I$prefix/include"
    -DCMAKE_CXX_FLAGS="-I$prefix/include"
  )

  log "[$sdk] leveldb"
  cmake -S deps/leveldb -B "$bdir/leveldb" "${common[@]}" \
    -DLEVELDB_BUILD_BENCHMARKS=OFF -DLEVELDB_BUILD_TESTS=OFF
  cmake --build "$bdir/leveldb" --target install

  log "[$sdk] marisa-trie"
  cmake -S deps/marisa-trie -B "$bdir/marisa" "${common[@]}" \
    -DBUILD_TESTING=OFF -DENABLE_TOOLS=OFF
  cmake --build "$bdir/marisa" --target install

  log "[$sdk] yaml-cpp"
  cmake -S deps/yaml-cpp -B "$bdir/yaml-cpp" "${common[@]}" \
    -DYAML_CPP_BUILD_CONTRIB=OFF -DYAML_CPP_BUILD_TESTS=OFF -DYAML_CPP_BUILD_TOOLS=OFF
  cmake --build "$bdir/yaml-cpp" --target install

  log "[$sdk] opencc (library only; dictionaries come from the scheme data)"
  cmake -S deps/opencc -B "$bdir/opencc" "${common[@]}" \
    -DOPENCC_BUILD_DATA=OFF -DOPENCC_BUILD_TOOLS=OFF -DUSE_SYSTEM_MARISA=ON \
    -DENABLE_GTEST=OFF -DENABLE_BENCHMARK=OFF -DBUILD_DOCUMENTATION=OFF \
    -DBUILD_PYTHON=OFF -DBUILD_OPENCC_JIEBA_PLUGIN=OFF
  cmake --build "$bdir/opencc" --target libopencc
  mkdir -p "$prefix/include/opencc"
  cp deps/opencc/src/*.h deps/opencc/src/*.hpp "$prefix/include/opencc/" 2>/dev/null || true
  find "$bdir/opencc" -name 'opencc_config.h' -exec cp {} "$prefix/include/opencc/" \;
  find "$bdir/opencc" -name 'libopencc*.a' -exec cp {} "$prefix/lib/libopencc.a" \;

  log "[$sdk] librime"
  cmake -S . -B "$bdir/librime" "${common[@]}" \
    -DBUILD_STATIC=ON -DBUILD_TEST=OFF -DBUILD_DATA=OFF -DBUILD_SAMPLE=OFF \
    -DENABLE_LOGGING=ON -DENABLE_EXTERNAL_PLUGINS=OFF \
    -DBOOST_ROOT="$SRC/deps/boost" -DBoost_NO_SYSTEM_PATHS=ON
  cmake --build "$bdir/librime" --target rime-static

  log "[$sdk] merging static libraries"
  local librime yamlcpp
  librime="$(find "$bdir/librime" -name 'librime.a' -print -quit)"
  yamlcpp="$(find "$prefix/lib" -name 'libyaml-cpp*.a' -print -quit)"
  local libs=("$librime" "$prefix/lib/libleveldb.a" "$prefix/lib/libmarisa.a"
              "$prefix/lib/libopencc.a" "$yamlcpp")
  rm -f "$outdir/libCRime.a"
  libtool -static -no_warning_for_no_symbols -o "$outdir/libCRime.a" "${libs[@]}"

  cp src/rime_api.h src/rime_api_deprecated.h src/rime_api_stdbool.h src/rime_levers_api.h \
     "$outdir/include/"
  cat > "$outdir/include/module.modulemap" <<'EOF'
module CRime {
  header "rime_api.h"
  header "rime_levers_api.h"
  export *
}
EOF
}

build_platform iphoneos
build_platform iphonesimulator

log "Creating CRime.xcframework"
rm -rf "$OUT/CRime.xcframework"
xcodebuild -create-xcframework \
  -library "$WORK/out-iphoneos/libCRime.a" -headers "$WORK/out-iphoneos/include" \
  -library "$WORK/out-iphonesimulator/libCRime.a" -headers "$WORK/out-iphonesimulator/include" \
  -output "$OUT/CRime.xcframework"
cp "$WORK/version-info.txt" "$OUT/CRime.version.txt"
ls -la "$OUT/CRime.xcframework"
log "Done"
