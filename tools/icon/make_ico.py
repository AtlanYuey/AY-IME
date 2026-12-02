#!/usr/bin/env python3
"""Builds windows/resources/ayime.ico: the moon icon (moon.py) as a rounded square
with transparent corners. Sizes up to 24 px drop the glow and ripples so the
crescent stays crisp in the notification area and the language list."""
import sys

from PIL import Image, ImageDraw

from moon import draw

SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]


def icon(size: int) -> Image.Image:
    S = max(512, size * 8)
    small = size <= 24
    out = draw(S, small).convert("RGBA")
    mask = Image.new("L", (S, S), 0)
    inset = S * (0.0 if small else 0.06)
    # Continuous-looking corners: a generous radius, like an app icon.
    ImageDraw.Draw(mask).rounded_rectangle((inset, inset, S - inset, S - inset), radius=S * 0.225, fill=255)
    out.putalpha(mask)
    return out.resize((size, size), Image.LANCZOS)


def main(path: str) -> None:
    images = [icon(s) for s in SIZES]
    images[-1].save(path, format="ICO", sizes=[(s, s) for s in SIZES], append_images=images[:-1])


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "ayime.ico")
