#!/usr/bin/env python3
"""Looks at the package as it is released: R8 has shrunk and renamed it, which the other tests do not see.
  release-look.py <unsigned apk> <folder for the pictures> [abi]
With an abi the emulator runs that part of the package, arm64-v8a as on a phone: it translates the instructions. Signs it with a key for this one time, installs it, opens every page and types a word in the search of the settings."""
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time

APP = "com.atlanyuey.ayime"
PAGES = ["look", "fonts", "typing", "feel", "ai", "devices", "clouds", "words", "about", "guide"]
apk, out = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve()
abi = sys.argv[3] if len(sys.argv) > 3 else ""
out.mkdir(parents=True, exist_ok=True)
here = pathlib.Path(__file__).resolve().parent


def run(*command, **options):
    return subprocess.run(command, check=True, capture_output=True, text=True, **options).stdout


def shell(command):
    return subprocess.run(["adb", "shell", command], capture_output=True, text=True).stdout.strip()


def picture(name):
    (out / f"release-{abi and abi + '-'}{name}.png").write_bytes(subprocess.run(["adb", "exec-out", "screencap", "-p"], capture_output=True).stdout)


def nodes():
    """What is on the screen, the keyboard too: (name, text, middle)."""
    shell("rm -f /sdcard/w.xml; uiautomator dump --windows /sdcard/w.xml")
    found = []
    for node in re.findall(r"<node [^>]*>", shell("cat /sdcard/w.xml")):
        get = lambda key: (re.search(rf' {key}="([^"]*)"', node) or ["", ""])[1]
        box = [int(n) for n in re.findall(r"\d+", get("bounds"))]
        if len(box) == 4:
            found.append((get("content-desc"), get("text"), ((box[0] + box[2]) // 2, (box[1] + box[3]) // 2)))
    return found


def tap(name, seconds=8):
    end = time.time() + seconds
    while time.time() < end:
        for desc, text, (x, y) in nodes():
            if name in (desc, text):
                shell(f"input tap {x} {y}")
                return
        time.sleep(0.5)
    picture("missing")
    sys.exit(f"'{name}' is not on the screen: {[n[0] or n[1] for n in nodes()][:80]}")


with tempfile.TemporaryDirectory() as temp:
    key, word = f"{temp}/key.p12", f"{temp}/word"
    pathlib.Path(word).write_text("only-once\n")
    run("keytool", "-genkeypair", "-keystore", key, "-storetype", "PKCS12", "-storepass:file", word, "-alias", "ayime",
        "-keyalg", "RSA", "-dname", "CN=once", "-validity", "2")
    run("bash", str(here / "sign.sh"), str(apk), f"{temp}/signed.apk", key, word)
    for package in (f"{APP}.test", APP):
        subprocess.run(["adb", "uninstall", package], capture_output=True)
    print(run("adb", "install", *(["--abi", abi] if abi else []), f"{temp}/signed.apk").strip())
print("runs as", shell(f"dumpsys package {APP} | grep -m1 primaryCpuAbi").strip())

shell("logcat -c")
shell("settings put secure show_ime_with_hard_keyboard 1")
shell(f"ime enable {APP}/.keyboard.KeyboardService")
shell(f"ime set {APP}/.keyboard.KeyboardService")
start = time.time()
shell(f"am start -n {APP}/.ui.MainActivity")
time.sleep(4)
picture("start")
while shell(f"pidof {APP}:build") or time.time() - start < 15:   # the dictionaries
    if time.time() - start > 300:
        sys.exit("the dictionaries are never ready")
    time.sleep(2)
print(f"ready after {time.time() - start:.0f} s")
process = shell(f"pidof {APP}")
picture("home")
for page in PAGES:
    shell(f"am start -a android.intent.action.VIEW -d ayime://{page} {APP}")
    time.sleep(1.5)
    picture(page)
shell("am start -a android.settings.APP_SEARCH_SETTINGS")
time.sleep(4)
for letter in "YUEYING":
    tap(letter)
time.sleep(1)
picture("typing")
tap("空格")
time.sleep(1)
picture("typed")
typed = any("月影" in text for _, text, _ in nodes())
crashes = [line for line in shell("logcat -d -v brief").splitlines() if re.search(r"FATAL EXCEPTION|Fatal signal|ANR in com\.atlan", line)]
print("typed:", typed, "| same process:", process == shell(f"pidof {APP}"), "| crashes:", crashes[:5])
if crashes:
    print(shell("logcat -d -b crash")[:6000])
sys.exit(0 if typed and not crashes and process == shell(f"pidof {APP}") else 1)
