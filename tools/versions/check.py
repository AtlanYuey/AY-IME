#!/usr/bin/env python3
"""Compares what the builds use with the newest there is. Betas are only named, not taken, except for Xcode.

    check.py            prints the list; ends with 1 if something is older than it could be
    check.py --update   also writes the newest versions into versions.env, data/sense/model.json and
                        the workflows. Build and test both editions afterwards, before anybody gets them.

Needs git and the network, no account."""
import json
import pathlib
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ElementTree

ROOT = pathlib.Path(__file__).resolve().parents[2]
ENV = ROOT / "versions.env"
MODEL = ROOT / "data/sense/model.json"
LIBRARIES = ROOT / "android/gradle/libs.versions.toml"
WRAPPER = ROOT / "android/gradle/wrapper/gradle-wrapper.properties"
WORKFLOWS = sorted((ROOT / ".github/workflows").glob("*.yml"))


def refs(repository, *patterns):
    """Name of every ref -> commit (of the tagged commit, for tags that are objects)."""
    out = subprocess.run(["git", "ls-remote", f"https://github.com/{repository}", *patterns],
                         check=True, capture_output=True, text=True, timeout=60).stdout
    found = {}
    for line in out.splitlines():
        commit, name = line.split("\t")
        if name.endswith("^{}") or name not in found:
            found[name.removesuffix("^{}")] = commit
    return found


def number(text):
    return tuple(int(n) for n in re.findall(r"\d+", text))


def newest_tag(repository, form):
    """Newest tag of that form; its group is the version."""
    tags = [(number(m[1]), m[1], commit) for name, commit in refs(repository, "refs/tags/*").items()
            if (m := re.fullmatch("refs/tags/" + form, name))]
    return max(tags)[1:]


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "version-check"})
    for wait in (3, 10, 30, 0):   # Maven Central does not like many questions at once
        try:
            with urllib.request.urlopen(request, timeout=60) as answer:
                return answer.read()
        except urllib.error.HTTPError as problem:
            if problem.code != 429 or not wait:
                raise
            time.sleep(wait)


def page(url):
    return json.loads(fetch(url))


def library(module):
    """Newest release of a library for Android or Java."""
    group, name = module.split(":")
    ours = group.startswith(("androidx.", "com.android.", "com.google.android."))
    root = "https://dl.google.com/android/maven2" if ours else "https://repo1.maven.org/maven2"
    versions = ElementTree.fromstring(fetch(f"{root}/{group.replace('.', '/')}/{name}/maven-metadata.xml")).iter("version")
    return max((v.text for v in versions if re.fullmatch(r"\d+(\.\d+)+", v.text)), key=number)


def sdk():
    """Newest stable part of every kind that the Android SDK has."""
    found = {}
    for part in ElementTree.fromstring(fetch("https://dl.google.com/android/repository/repository2-3.xml")).iter("remotePackage"):
        m = re.fullmatch(r"(platforms;android-|build-tools;|ndk;|cmake;)(\d+(?:\.\d+)*)", part.get("path"))
        if m and part.find("channelRef").get("ref") == "channel-0":
            found[m[1]] = max(found.get(m[1], "0"), m[2], key=number)
    return found


def webview2():
    versions = page("https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/index.json")["versions"]
    return max((v for v in versions if "-" not in v), key=number)


def main():
    update = "--update" in sys.argv
    env = dict(re.findall(r"^([A-Z_0-9]+)=(.*)$", ENV.read_text(encoding="utf-8"), re.M))
    model = json.loads(MODEL.read_text(encoding="utf-8"))
    old, failed = [], []

    def row(what, now, find, write):
        try:
            newest = find()
        except Exception as problem:
            failed.append(what)
            print(f"?  {what}: {now}, the newest is unknown ({problem})")
            return
        same = now == newest
        print(f"{'=' if same else '>'}  {what}: {now}" + ("" if same else f" -> {newest}"))
        if not same:
            old.append(what)
            if update:
                write(newest)

    def into_env(key):
        def write(value):
            text = ENV.read_text(encoding="utf-8")
            ENV.write_text(re.sub(rf"^{key}=.*$", f"{key}={value}", text, flags=re.M), encoding="utf-8", newline="\n")
        return write

    for what, key, find in [
        ("librime", "LIBRIME_VERSION", lambda: newest_tag("rime/librime", r"(\d+\.\d+\.\d+)")[0]),
        ("librime-lua", "LIBRIME_LUA", lambda: refs("hchunhui/librime-lua", "HEAD")["HEAD"]),
        ("librime-octagram", "LIBRIME_OCTAGRAM", lambda: refs("lotem/librime-octagram", "HEAD")["HEAD"]),
        ("WebView2", "WEBVIEW2_VERSION", webview2),
        ("Inno Setup", "INNO_VERSION", lambda: newest_tag("jrsoftware/issrc", r"is-(\d+_\d+_\d+)")[0].replace("_", ".")),
        ("AtlanYuey Sans", "FONT_VERSION", lambda: newest_tag("AtlanYuey/AY-Fonts", r"v(\d+(?:\.\d+)+)")[0]),
    ]:
        row(what, env[key], find, into_env(key))

    parts = {}
    for what, key, kind in [
        ("Android SDK", "ANDROID_COMPILE_SDK", "platforms;android-"),
        ("Android build tools", "ANDROID_BUILD_TOOLS", "build-tools;"),
        ("Android NDK", "ANDROID_NDK_VERSION", "ndk;"),
        ("CMake of the Android SDK", "ANDROID_CMAKE_VERSION", "cmake;"),
    ]:
        row(what, env[key], lambda kind=kind: (parts or parts.update(sdk()) or parts)[kind], into_env(key))

    def into(file, form):
        def write(value):
            text = file.read_text(encoding="utf-8")
            file.write_text(re.sub(form, lambda m: m[1] + value + m[2], text, flags=re.M), encoding="utf-8", newline="\n")
        return write

    row("Gradle", re.search(r"gradle-([\d.]+)-bin", WRAPPER.read_text(encoding="utf-8"))[1],
        lambda: page("https://services.gradle.org/versions/current")["version"], into(WRAPPER, r"(gradle-)[\d.]+(-bin)"))
    libraries = LIBRARIES.read_text(encoding="utf-8")
    for name, now in re.findall(r'^([\w-]+) = "([\d.]+)"$', libraries, re.M):
        module = re.search(rf'module = "([^"]+)", version\.ref = "{name}"', libraries)
        plugin = re.search(rf'id = "([^"]+)", version\.ref = "{name}"', libraries)
        module = module[1] if module else f"{plugin[1]}:{plugin[1]}.gradle.plugin"
        row(module, now, lambda module=module: library(module), into(LIBRARIES, rf'^({name} = ")[\d.]+(")$'))

    def llama(version):
        text = MODEL.read_text(encoding="utf-8")
        commit = newest_tag("ggml-org/llama.cpp", r"(v\d+\.\d+\.\d+)")[1]
        text = text.replace(model["runtime"]["version"], version).replace(model["runtime"]["commit"], commit)
        MODEL.write_text(text, encoding="utf-8", newline="\n")

    row("llama.cpp", model["runtime"]["version"],
        lambda: newest_tag("ggml-org/llama.cpp", r"(v\d+\.\d+\.\d+)")[0], llama)

    used = {use for file in WORKFLOWS for use in re.findall(r"uses: ([\w-]+/[\w-]+)[\w/-]*@(v\d+)", file.read_text(encoding="utf-8"))}
    for action, version in sorted(used):
        def action_version(newest, action=action, version=version):
            for file in WORKFLOWS:
                text = file.read_text(encoding="utf-8")
                file.write_text(re.sub(rf"(uses: {action}[\w/-]*)@{version}\b", rf"\1@{newest}", text), encoding="utf-8", newline="\n")
        row(action, version, lambda action=action: newest_tag(action, r"(v\d+)")[0], action_version)

    print("\nTaken new by every build, or to be looked at by a person:")
    try:
        xcodes = [x["version"] for x in page("https://xcodereleases.com/data.json") if x["name"] == "Xcode"]
        latest = xcodes[0]
        kind = next(iter(latest["release"]))
        print(f"   Xcode: {latest['number']} ({latest['build']}, {kind}); the builds take the newest one that the machine has "
              f"(runs-on in .github/workflows/ios.yml)")
    except Exception as problem:
        print(f"?  Xcode: unknown ({problem})")
    try:
        chime = page("https://huggingface.co/api/models/mlpupil/chime-models")
        names = sorted({str(pathlib.PurePosixPath(f["rfilename"]).parent) for f in chime["siblings"] if f["rfilename"].startswith("ios/")})
        print(f"   {model['name']}, chosen {model['chosen']}; its page changed {chime['lastModified'][:10]} and has: {', '.join(names)}")
        print("   A newer model takes its place only if it is better: docs/SENSE.md")
    except Exception as problem:
        print(f"?  Chime: unknown ({problem})")
    return 2 if failed else int(bool(old) and not update)


if __name__ == "__main__":
    sys.exit(main())
