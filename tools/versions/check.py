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
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
ENV = ROOT / "versions.env"
MODEL = ROOT / "data/sense/model.json"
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


def page(url):
    request = urllib.request.Request(url, headers={"User-Agent": "version-check"})
    with urllib.request.urlopen(request, timeout=60) as answer:
        return json.load(answer)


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
