#!/usr/bin/env python3
"""Draws the AY-IME app icon (1024×1024, opaque): a crescent moon over water."""
import sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter

S = 2048  # supersampled canvas, downscaled at the end


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def main(out: str) -> None:
    top, bottom = (24, 28, 72), (88, 62, 170)
    bg = Image.new("RGB", (S, S))
    px = bg.load()
    for y in range(S):
        for x in range(S):
            t = min(1.0, max(0.0, (0.75 * y + 0.25 * x) / S))
            px[x, y] = lerp(top, bottom, t)

    # Soft glow behind the moon.
    glow = Image.new("L", (S, S), 0)
    ImageDraw.Draw(glow).ellipse((S * 0.18, S * 0.10, S * 0.82, S * 0.74), fill=120)
    glow = glow.filter(ImageFilter.GaussianBlur(S * 0.09))
    bg = Image.composite(Image.new("RGB", (S, S), (150, 140, 230)), bg, glow)

    # Crescent: a disc minus an offset disc.
    cx, cy, r = S * 0.50, S * 0.42, S * 0.25
    disc = Image.new("L", (S, S), 0)
    ImageDraw.Draw(disc).ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    cut = Image.new("L", (S, S), 0)
    ox, oy = cx + r * 0.42, cy - r * 0.30
    ImageDraw.Draw(cut).ellipse((ox - r * 0.92, oy - r * 0.92, ox + r * 0.92, oy + r * 0.92), fill=255)
    moon = ImageChops.subtract(disc, cut)
    bg = Image.composite(Image.new("RGB", (S, S), (255, 244, 214)), bg, moon)

    # Reflection: ripples on the water.
    ripples = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(ripples)
    h = S * 0.022
    for i, (w, a) in enumerate([(0.30, 200), (0.20, 150), (0.11, 105)]):
        y = S * (0.765 + i * 0.062)
        d.rounded_rectangle((S * (0.5 - w / 2), y, S * (0.5 + w / 2), y + h), radius=h / 2, fill=a)
    bg = Image.composite(Image.new("RGB", (S, S), (255, 238, 200)), bg, ripples)

    bg.resize((1024, 1024), Image.LANCZOS).save(out, optimize=True)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "icon.png")
