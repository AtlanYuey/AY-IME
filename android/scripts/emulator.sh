#!/usr/bin/env bash
# Runs the tests of the Android edition in an emulator (needs /dev/kvm) and fetches their pictures.
#   emulator.sh <system image> <device> <class, class#test or ''>
#   emulator.sh 'android-37.2;google_apis' medium_phone com.atlanyuey.ayime.KeyboardTest
# Output: android/pictures/*.png, android/pictures/log.txt
set -uo pipefail
IMAGE="system-images;$1;x86_64" DEVICE="$2" CLASS="${3:-}"
cd "$(dirname "$0")/.."
source ../versions.env
PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
OUT="$PWD/pictures"
mkdir -p "$OUT"

(yes || true) 2> /dev/null | sdkmanager --install emulator platform-tools "build-tools;$ANDROID_BUILD_TOOLS" "$IMAGE" > "$OUT/sdk.txt" 2>&1
[ -x "$ANDROID_HOME/emulator/emulator" ] && [ -d "$ANDROID_HOME/${IMAGE//;//}" ] || { tr '\r' '\n' < "$OUT/sdk.txt" | tail -5; exit 1; }
# Else the two tools look in different places when XDG_CONFIG_HOME is set.
export ANDROID_AVD_HOME="$HOME/.android/avd"
mkdir -p "$ANDROID_AVD_HOME"
echo no | avdmanager create avd -n test -k "$IMAGE" -d "$DEVICE" --force > "$OUT/avd.txt" 2>&1
CONFIG="$ANDROID_AVD_HOME/test.avd/config.ini"
[ -f "$CONFIG" ] || { cat "$OUT/avd.txt"; exit 1; }
sed -i -E '/^(hw.ramSize|disk.dataPartition.size|hw.keyboard) *=/d' "$CONFIG"
printf 'hw.ramSize=4096\ndisk.dataPartition.size=6G\nhw.keyboard=no\n' >> "$CONFIG"
emulator -avd test -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -cores "$(nproc)" -qemu -cpu host > "$OUT/emulator.txt" 2>&1 &
EMULATOR=$!
for _ in $(seq 120); do
  adb get-state > /dev/null 2>&1 && break
  kill -0 $EMULATOR 2> /dev/null || { tail -20 "$OUT/emulator.txt"; exit 1; }
  sleep 2
done
grep -iE 'error|fatal|panic' "$OUT/emulator.txt" | head -5
for _ in $(seq 120); do [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 2; done
adb shell getprop ro.build.version.release_or_codename
adb shell settings put global window_animation_scale 1
# Nothing may cover the keyboard: no hints for the stylus or the gesture bar, no other keyboard's questions.
adb shell settings put secure immersive_mode_confirmations confirmed
adb shell settings put secure stylus_handwriting_enabled 0
# The emulator has a keyboard with real keys, which would keep the one on the screen away.
adb shell settings put secure show_ime_with_hard_keyboard 1
adb install -r -g "$PWD"/app/build/outputs/apk/debug/app-debug.apk || exit 1
adb install -r "$PWD"/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk || exit 1
# The computers and the cloud storage that the tests talk to. 127.0.0.1 of the phone is this machine.
if python3 -m venv "$OUT/../build/venv" && "$OUT/../build/venv/bin/pip" -q install cryptography; then
  PY="$OUT/../build/venv/bin/python"
  "$PY" ../ios/UITests/computer.py 47999 "$OUT" > "$OUT/link" 2> "$OUT/computer-errors.txt" &
  "$PY" ../ios/UITests/cloud.py 47998 "$OUT" > "$OUT/cloud" 2> "$OUT/cloud-errors.txt" &
  for file in link cloud; do
    for _ in $(seq 40); do [ -s "$OUT/$file" ] && break; sleep 0.5; done
    adb push "$OUT/$file" "/data/local/tmp/ayime-$file" > /dev/null
  done
  for port in 47998 47999 48000; do adb reverse "tcp:$port" "tcp:$port" > /dev/null; done
fi
echo "the processor: $(adb shell grep -m1 flags /proc/cpuinfo | tr ' ' '\n' | grep -xE 'avx2|fma|bmi2|sse4_2' | tr '\n' ' ')"
adb logcat -c
adb logcat -v time > "$OUT/logcat.txt" &
LOG=$!
adb shell am instrument -w ${CLASS:+-e class "$CLASS"} com.atlanyuey.ayime.test/androidx.test.runner.AndroidJUnitRunner | tee "$OUT/log.txt"
PICTURES=/sdcard/Android/data/com.atlanyuey.ayime/files/pictures
adb pull $PICTURES "$OUT/shots" > /dev/null || {   # Android 11 lets only the app itself in there
  mkdir -p "$OUT/shots"
  adb exec-out run-as com.atlanyuey.ayime tar -c -C $PICTURES . | tar -x -C "$OUT/shots"
}
kill $LOG
echo '==== what the tests say'
grep -E ' I/TEST ' "$OUT/logcat.txt" | sed -E 's/^.*I\/TEST *\([ 0-9]+\): //' | cut -c1-900
echo '==== crashes'
grep -E 'FATAL EXCEPTION|F/libc|F/DEBUG|ANR in com.atlan' -A 25 "$OUT/logcat.txt" | head -150
PASSED=0
grep -qE '^OK \(' "$OUT/log.txt" || PASSED=1
if [ -n "${RELEASE:-}" ]; then
  echo '==== the package as it is released'
  APK=$(find ../"$(dirname "$RELEASE")" -name "$(basename "$RELEASE")" | head -1)
  python3 scripts/release-look.py "$APK" "$OUT" || PASSED=1
  # Phones run the other half of the package, which nothing above has touched.
  if adb shell getprop ro.product.cpu.abilist | grep -q arm64-v8a; then
    echo '==== the same as on a phone'
    python3 scripts/release-look.py "$APK" "$OUT" arm64-v8a || PASSED=1
  else
    echo 'this image cannot run arm64'
    PASSED=1
  fi
fi
adb emu kill > /dev/null 2>&1
exit $PASSED
