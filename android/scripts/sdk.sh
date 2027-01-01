#!/usr/bin/env bash
# Installs the versions named in versions.env into $ANDROID_HOME.   sdk.sh ndk | all
set -euo pipefail
source "$(dirname "$0")/../../versions.env"
WANTED=("ndk;$ANDROID_NDK_VERSION" "cmake;$ANDROID_CMAKE_VERSION")
[ "${1:-all}" = ndk ] || WANTED+=("platforms;android-$ANDROID_COMPILE_SDK" "build-tools;$ANDROID_BUILD_TOOLS" platform-tools)
MANAGER="$(ls -d "$ANDROID_HOME"/cmdline-tools/{latest,*}/bin/sdkmanager 2>/dev/null | head -1)"
(yes || true) | "$MANAGER" --licenses > /dev/null 2>&1 || true
for _ in 1 2 3; do
  "$MANAGER" --install "${WANTED[@]}" | grep -vE '^\[|^ *$' || true
  [ -d "$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION" ] && exit 0
  sleep 5
done
exit 1
