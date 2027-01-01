#!/usr/bin/env python3
"""Draws every picture of the app icon (mark.py) into the repository: python3 tools/icon/make_icons.py

iOS: light, dark and tinted, 1024 px, opaque. Windows: ayime.ico (dark; the programs, the installer
and the list of input methods, where it cannot change) and the notification icon for dark and
light taskbars, without a background. Android: the same shapes as vector drawables; the launcher cuts
the icon out, and colours it itself where the user wants that.
Needs Pillow and shapely."""
import io
import struct
from pathlib import Path

from PIL import Image

from mark import DARK, LARGE, LIGHT, SMALL, TINTED, TINY, mark, outline, tile

ROOT = Path(__file__).resolve().parents[2]
SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
TRAY = [16, 20, 24, 32, 40, 48]


def _encode_bmp_dib(img: Image.Image) -> bytes:
    """32-bit BGRA bottom-up DIB + 1bpp AND mask for <=48 px ICO compatibility."""
    rgba = img.convert("RGBA")
    w, h = rgba.size
    header = struct.pack(
        "<IIIHHIIIIII",
        40,      # biSize
        w,       # biWidth
        h * 2,   # biHeight (XOR + AND)
        1,       # biPlanes
        32,      # biBitCount
        0,       # BI_RGB
        0,       # biSizeImage
        0, 0, 0, 0,
    )
    px = rgba.load()
    xor_rows = bytearray()
    and_stride = ((w + 31) // 32) * 4
    and_rows = bytearray()
    for y in range(h - 1, -1, -1):
        and_row = bytearray(and_stride)
        for x in range(w):
            r, g, b, a = px[x, y]
            xor_rows += bytes((b, g, r, a))
            if a == 0:
                and_row[x // 8] |= 0x80 >> (x % 8)
        and_rows += and_row
    return header + bytes(xor_rows) + bytes(and_rows)


def _encode_png(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def write_ico(path: Path, images: list[Image.Image]) -> None:
    entries = [(im.width, _encode_bmp_dib(im) if im.width <= 48 else _encode_png(im)) for im in images]
    out = bytearray(struct.pack("<HHH", 0, 1, len(entries)))
    offset = 6 + 16 * len(entries)
    for s, payload in entries:
        dim = 0 if s >= 256 else s
        out += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(payload), offset)
        offset += len(payload)
    for _, payload in entries:
        out += payload
    path.write_bytes(out)


def windows(px: int) -> Image.Image:
    if px <= 40:
        return tile(px, SMALL, DARK, radius=0.225)
    return tile(px, LARGE, DARK, inset=0.05, radius=0.2)


def android(name: str, shape, colours, size: int, dp: int) -> None:
    """`size`: of the square that the 1024 of the mark lie in the middle of."""
    paths = "".join(f'''
    <path
        android:fillColor="{colour}"
        android:fillType="evenOdd"
        android:pathData="{data}" />''' for data, colour in zip(outline(shape, (size - 1024) / 2), colours))
    (ROOT / f"android/app/src/main/res/drawable/{name}.xml").write_text(f'''<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="{dp}dp"
    android:height="{dp}dp"
    android:viewportWidth="{size}"
    android:viewportHeight="{size}">{paths}
</vector>
''')


def main() -> None:
    ios = ROOT / "ios/App/Assets.xcassets/AppIcon.appiconset"
    for name, colours in (("AppIcon", LIGHT), ("AppIcon-Dark", DARK), ("AppIcon-Tinted", TINTED)):
        tile(1024, LARGE, colours).convert("L" if colours is TINTED else "RGB").save(ios / f"{name}.png", optimize=True)
    res = ROOT / "windows/resources"
    write_ico(res / "ayime.ico", [windows(s) for s in SIZES])
    for name, colours in (("dark", DARK), ("light", LIGHT)):
        write_ico(res / f"tray-{name}.ico", [mark(s, TINY if s <= 20 else SMALL, colours, 1.06) for s in TRAY])
    # A launcher shows the inner 72 of 108 dp.
    android("icon_mark", LARGE, ("@color/icon_a", "@color/icon_ring"), 1536, 108)
    android("icon_mono", LARGE, ("#FFFFFFFF", "#FFFFFFFF"), 1536, 108)
    android("ic_mark", SMALL, ("#FFFFFFFF", "#FFFFFFFF"), 1024, 24)


if __name__ == "__main__":
    main()
