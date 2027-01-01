#!/usr/bin/env bash
# Signs a package with the key of its owner. The key never enters this repository.
#   sign.sh <unsigned.apk> <signed.apk> <key.p12> <file with its password>
# Every later version has to be signed with the same key: Android refuses an update from another one.
set -euo pipefail
source "$(dirname "$0")/../../versions.env"
TOOLS="$ANDROID_HOME/build-tools/$ANDROID_BUILD_TOOLS"
"$TOOLS/zipalign" -c -P 16 4 "$1" || { echo "the package is not aligned"; exit 1; }
"$TOOLS/apksigner" sign --ks "$3" --ks-type PKCS12 --ks-key-alias ayime --ks-pass "file:$4" \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true --out "$2" "$1"
rm -f "$2.idsig"
"$TOOLS/apksigner" verify --verbose --print-certs "$2" | grep -E 'Verifies|v[0-9.]+ scheme|SHA-1|SHA-256 digest|DN'
"$TOOLS/aapt2" dump badging "$2" | grep -E "^package|sdkVersion|targetSdk|native-code|application-label:"
