#!/usr/bin/env python3
"""Turns icons of Lucide (https://lucide.dev, ISC license) into vector drawables for the Android app.
  npm pack lucide-static && tar xzf lucide-static-*.tgz
  android_icons.py package/icons
Writes android/app/src/main/res/drawable/ic_*.xml. An icon is added by adding its name here."""
import pathlib
import sys
import xml.etree.ElementTree as ET

ICONS = {   # name in the app: name in Lucide; "+" fills it
    "shift": "arrow-big-up", "shift_on": "+arrow-big-up", "caps_lock": "+arrow-big-up-dash", "delete": "delete", "globe": "globe",
    "back": "arrow-left", "up": "chevron-up", "down": "chevron-down", "left": "chevron-left", "right": "chevron-right",
    "expand": "chevrons-up-down", "nine_keys": "grid-3x3", "keyboard": "keyboard", "clipboard": "clipboard-list",
    "paste": "clipboard-paste", "cursor": "text-cursor-input", "close": "x", "line_start": "arrow-left-to-line",
    "line_end": "arrow-right-to-line", "text_start": "arrow-up-to-line", "text_end": "arrow-down-to-line", "copy": "copy",
    "cut": "scissors", "trash": "trash-2", "send": "arrow-up", "retry": "rotate-cw", "hide": "keyboard-off",
    "check": "check", "plus": "plus", "minus": "minus", "edit": "pencil", "palette": "palette", "devices": "monitor-smartphone",
    "computer": "monitor", "laptop": "laptop", "phone": "smartphone", "tablet": "tablet", "cloud": "cloud", "cloud_off": "cloud-off",
    "sync": "refresh-cw", "translate": "languages", "words": "book-a", "fire": "flame", "settings": "settings-2", "typing": "type",
    "link": "link", "external": "external-link", "qr": "qr-code", "scan": "scan-line", "eye": "eye", "eye_off": "eye-off",
    "info": "info", "warning": "triangle-alert", "key": "key-round", "sparkles": "sparkles", "font": "a-large-small",
    "vibrate": "vibrate", "drive": "hard-drive", "test": "message-square-text", "more": "ellipsis-vertical", "license": "scale",
    "done": "circle-check", "circle": "circle", "logout": "log-out", "search": "search", "wifi": "wifi", "star": "star",
}
NS = "{http://www.w3.org/2000/svg}"


def path(e):
    g = lambda name, default=0.0: float(e.get(name, default))
    tag = e.tag.removeprefix(NS)
    if tag == "path":
        return e.get("d")
    if tag == "line":
        return f"M{g('x1'):g} {g('y1'):g}L{g('x2'):g} {g('y2'):g}"
    if tag in ("circle", "ellipse"):
        rx, ry = (g("r"), g("r")) if tag == "circle" else (g("rx"), g("ry"))
        x, y = g("cx"), g("cy")
        return f"M{x - rx:g} {y:g}a{rx:g} {ry:g} 0 1 0 {2 * rx:g} 0a{rx:g} {ry:g} 0 1 0 {-2 * rx:g} 0z"
    if tag in ("polyline", "polygon"):
        numbers = e.get("points").replace(",", " ").split()
        return "M" + "L".join(" ".join(p) for p in zip(numbers[::2], numbers[1::2])) + ("z" if tag == "polygon" else "")
    if tag == "rect":
        x, y, w, h = g("x"), g("y"), g("width"), g("height")
        r = g("rx", e.get("ry", 0))
        if not r:
            return f"M{x:g} {y:g}h{w:g}v{h:g}h{-w:g}z"
        a = f"a{r:g} {r:g} 0 0 1"
        return (f"M{x + r:g} {y:g}h{w - 2 * r:g}{a} {r:g} {r:g}v{h - 2 * r:g}{a} {-r:g} {r:g}"
                f"h{2 * r - w:g}{a} {-r:g} {-r:g}v{2 * r - h:g}{a} {r:g} {-r:g}z")
    sys.exit(f"unknown element {tag}")


source = pathlib.Path(sys.argv[1])
target = pathlib.Path(__file__).resolve().parents[2] / "android/app/src/main/res/drawable"
target.mkdir(parents=True, exist_ok=True)
for name, icon in ICONS.items():
    fill = '\n        android:fillColor="#FFFFFFFF"' if icon.startswith("+") else ""
    root = ET.parse(source / f"{icon.removeprefix('+')}.svg").getroot()
    paths = "".join(f'''
    <path
        android:pathData="{path(e)}"{fill}
        android:strokeColor="#FFFFFFFF"
        android:strokeWidth="1.75"
        android:strokeLineCap="round"
        android:strokeLineJoin="round" />''' for e in root)
    (target / f"ic_{name}.xml").write_text(f'''<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24">{paths}
</vector>
''')
print(len(ICONS), "icons")
