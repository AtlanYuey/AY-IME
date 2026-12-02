#!/usr/bin/env python3
"""Builds windows/resources/ayime.ico: the moon icon as a rounded square with
transparent corners. Sizes up to 24 px drop the glow and ripples so the
crescent stays crisp in the notification area and the language list."""
import sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter

SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def draw(size: int) -> Image.Image:
    S = max(256, size * 8)
    small = size <= 24
    top, bottom = (24, 28, 72), (88, 62, 170)
    grad = Image.new("RGB", (1, 256))
    for y in range(256):
        grad.putpixel((0, y), lerp(top, bottom, y / 255))
    bg = grad.resize((S, S), Image.BILINEAR)

    if not small:
        glow = Image.new("L", (S, S), 0)
        ImageDraw.Draw(glow).ellipse((S * 0.18, S * 0.10, S * 0.82, S * 0.74), fill=120)
        glow = glow.filter(ImageFilter.GaussianBlur(S * 0.09))
        bg = Image.composite(Image.new("RGB", (S, S), (150, 140, 230)), bg, glow)

    cx, cy = S * 0.50, S * (0.50 if small else 0.42)
    r = S * (0.31 if small else 0.25)
    disc = Image.new("L", (S, S), 0)
    ImageDraw.Draw(disc).ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    cut = Image.new("L", (S, S), 0)
    ox, oy = cx + r * 0.42, cy - r * 0.30
    k = 0.86 if small else 0.92
    ImageDraw.Draw(cut).ellipse((ox - r * k, oy - r * k, ox + r * k, oy + r * k), fill=255)
    moon = ImageChops.subtract(disc, cut)
    bg = Image.composite(Image.new("RGB", (S, S), (255, 244, 214)), bg, moon)

    if not small:
        ripples = Image.new("L", (S, S), 0)
        d = ImageDraw.Draw(ripples)
        h = S * 0.022
        for i, (w, a) in enumerate([(0.30, 200), (0.20, 150), (0.11, 105)]):
            y = S * (0.765 + i * 0.062)
            d.rounded_rectangle((S * (0.5 - w / 2), y, S * (0.5 + w / 2), y + h), radius=h / 2, fill=a)
        bg = Image.composite(Image.new("RGB", (S, S), (255, 238, 200)), bg, ripples)

    mask = Image.new("L", (S, S), 0)
    inset = S * (0.0 if small else 0.06)
    ImageDraw.Draw(mask).rounded_rectangle((inset, inset, S - inset, S - inset), radius=S * 0.22, fill=255)
    out = bg.convert("RGBA")
    out.putalpha(mask)
    return out.resize((size, size), Image.LANCZOS)


def main(path: str) -> None:
    images = [draw(s) for s in SIZES]
    images[-1].save(path, format="ICO", sizes=[(s, s) for s in SIZES], append_images=images[:-1])


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "ayime.ico")
