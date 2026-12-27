"""The AY-IME mark, shared by the iOS and Windows icon builders: a cool white
crescent over its reflection on dark water, on deep space blue fading to black."""
import math
from PIL import Image, ImageChops, ImageDraw, ImageFilter

BG_TOP = (22, 36, 64)       # deep space blue
BG_BOTTOM = (5, 7, 12)      # almost black, no tint
GLOW = (64, 128, 230)
MOON_TOP = (255, 255, 255)
MOON_BOTTOM = (196, 216, 255)
RIPPLE = (150, 192, 255)

# 4x4 Bayer ordered dithering matrix (values in [-0.5, +0.5)) to prevent 8-bit dark banding.
_BAYER4 = (
    (0, 8, 2, 10),
    (12, 4, 14, 6),
    (3, 11, 1, 9),
    (15, 7, 13, 5),
)


def _gradient(size: int, top, bottom, diagonal: float = 0.3) -> Image.Image:
    """Smooth per-pixel top-left to bottom-right blend with subtle ordered dithering."""
    n = min(size, 512)
    ramp = Image.new("RGB", (n, n))
    px = ramp.load()
    inv_n = 1.0 / max(1, n - 1)
    d0, d1, d2 = bottom[0] - top[0], bottom[1] - top[1], bottom[2] - top[2]
    t0, t1, t2 = top
    for y in range(n):
        by = _BAYER4[y & 3]
        vy = (1.0 - diagonal) * y
        for x in range(n):
            u = (vy + diagonal * x) * inv_n
            if u < 0.0:
                u = 0.0
            elif u > 1.0:
                u = 1.0
            t = u * u * (3.0 - 2.0 * u)  # smoothstep: soft, even fall-off
            dither = (by[x & 3] / 16.0) - 0.5
            r = max(0, min(255, int(round(t0 + d0 * t + dither))))
            g = max(0, min(255, int(round(t1 + d1 * t + dither))))
            b = max(0, min(255, int(round(t2 + d2 * t + dither))))
            px[x, y] = (r, g, b)
    if n != size:
        return ramp.resize((size, size), Image.BICUBIC)
    return ramp


def _supersampled_crescent(S: int, cx: float, cy: float, r: float, ox: float, oy: float, rk: float) -> Image.Image:
    """2x supersampled crescent mask so both tips stay crisp without jaggies."""
    ss = 2
    W = S * ss
    disc = Image.new("L", (W, W), 0)
    ImageDraw.Draw(disc).ellipse(
        ((cx - r) * ss, (cy - r) * ss, (cx + r) * ss, (cy + r) * ss), fill=255
    )
    cut = Image.new("L", (W, W), 0)
    ImageDraw.Draw(cut).ellipse(
        ((ox - rk) * ss, (oy - rk) * ss, (ox + rk) * ss, (oy + rk) * ss), fill=255
    )
    moon = ImageChops.subtract(disc, cut)
    return moon.resize((S, S), Image.LANCZOS)


def draw(S: int, small: bool = False) -> Image.Image:
    """An opaque S×S square. `small` drops the glow and ripples and enlarges the moon."""
    bg = _gradient(S, BG_TOP, BG_BOTTOM)

    cx, cy = S * 0.5, S * (0.5 if small else 0.43)
    r = S * (0.32 if small else 0.235)

    if not small:
        glow = Image.new("L", (S, S), 0)
        g = r * 1.9
        ImageDraw.Draw(glow).ellipse((cx - g, cy - g, cx + g, cy + g), fill=72)
        glow = glow.filter(ImageFilter.GaussianBlur(S * 0.08))
        bg = Image.composite(Image.new("RGB", (S, S), GLOW), bg, glow)

    ox, oy = cx + r * 0.46, cy - r * 0.34
    k = 0.85 if small else 0.9
    moon = _supersampled_crescent(S, cx, cy, r, ox, oy, r * k)

    if not small:
        halo = moon.filter(ImageFilter.GaussianBlur(S * 0.025)).point(lambda v: int(v * 0.55))
        bg = Image.composite(Image.new("RGB", (S, S), (170, 205, 255)), bg, halo)

    shade = Image.new("RGB", (S, S))
    top_y, bottom_y = int(math.floor(cy - r)), int(math.ceil(cy + r))
    sd = ImageDraw.Draw(shade)
    for y in range(S):
        t = min(1.0, max(0.0, (y - top_y) / max(1, bottom_y - top_y)))
        sd.line(
            [(0, y), (S, y)],
            fill=tuple(int(round(MOON_TOP[i] + (MOON_BOTTOM[i] - MOON_TOP[i]) * t)) for i in range(3)),
        )
    bg = Image.composite(shade, bg, moon)

    if not small:
        ripples = Image.new("L", (S, S), 0)
        d = ImageDraw.Draw(ripples)
        h = S * 0.019
        for i, (w, a) in enumerate([(0.34, 190), (0.22, 130), (0.11, 80)]):
            y = S * (0.765 + i * 0.058)
            d.rounded_rectangle((S * (0.5 - w / 2), y, S * (0.5 + w / 2), y + h), radius=h / 2, fill=a)
        bg = Image.composite(Image.new("RGB", (S, S), RIPPLE), bg, ripples)
    return bg
