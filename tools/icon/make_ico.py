#!/usr/bin/env python3
"""Builds windows/resources/ayime.ico: the moon icon (moon.py) as a rounded square
with transparent corners and a subtle cool-blue inner rim so it stays distinct on
dark Windows taskbars. Sizes up to 32 px drop the glow and ripples so the crescent
stays crisp in the notification area and the language list."""
import io
import struct
import sys

from PIL import Image, ImageDraw

from moon import draw

SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
RIM_COLOR = (150, 192, 255, 58)  # subtle glass rim for dark taskbars


def icon(size: int) -> Image.Image:
    S = max(512, size * 8)
    small = size <= 32
    out = draw(S, small).convert("RGBA")
    inset = S * (0.0 if small else 0.06)
    radius = S * 0.225

    # Subtle inner glass rim stroke so the dark icon separates from dark taskbars.
    rim = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    stroke = max(4, int(round(S / max(size, 1) * (1.2 if small else 1.1))))
    half = stroke / 2.0
    ImageDraw.Draw(rim).rounded_rectangle(
        (inset + half, inset + half, S - inset - half, S - inset - half),
        radius=max(1.0, radius - half),
        outline=RIM_COLOR,
        width=stroke,
    )
    out = Image.alpha_composite(out, rim)

    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle((inset, inset, S - inset, S - inset), radius=radius, fill=255)
    out.putalpha(mask)
    return out.resize((size, size), Image.LANCZOS)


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


def main(path: str) -> None:
    entries: list[tuple[int, bytes]] = []
    for s in SIZES:
        im = icon(s)
        payload = _encode_bmp_dib(im) if s <= 48 else _encode_png(im)
        entries.append((s, payload))

    out = bytearray(struct.pack("<HHH", 0, 1, len(entries)))
    offset = 6 + 16 * len(entries)
    for s, payload in entries:
        dim = 0 if s >= 256 else s
        out += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(payload), offset)
        offset += len(payload)
    for _, payload in entries:
        out += payload
    with open(path, "wb") as f:
        f.write(out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "ayime.ico")
