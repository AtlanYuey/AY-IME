#!/usr/bin/env bash
# Selects the newest Xcode of this Mac, betas included (a final one before a beta of the same version).
set -euo pipefail

newest="$(for app in /Applications/Xcode*.app; do
  [[ -L "$app" ]] && continue
  read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/version.plist"; }
  version="$(read_plist CFBundleShortVersionString)" build="$(read_plist ProductBuildVersion)"
  final=1
  [[ "$build" =~ [A-Z]5[0-9]{3}[a-z]$ ]] && final=0
  printf '%s\t%s\t%s\t%s\n' "$version" "$final" "$build" "$app"
done | sort -t$'\t' -k1,1V -k2,2n -k3,3V | tee /dev/stderr | tail -1 | cut -f4)"
sudo xcode-select -s "$newest"
xcodebuild -version
