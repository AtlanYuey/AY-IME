"""The AY-IME mark, shared by the iOS and Windows icon builders: a cool white
crescent over its reflection on dark water, on deep space blue fading to black."""
from PIL import Image, ImageChops, ImageDraw, ImageFilter

BG_TOP = (22, 36, 64)       # deep space blue
BG_BOTTOM = (5, 7, 12)      # almost black, no tint
GLOW = (64, 128, 230)
MOON_TOP = (255, 255, 255)
MOON_BOTTOM = (196, 216, 255)
RIPPLE = (150, 192, 255)


def _gradient(size: int, top, bottom, diagonal: float = 0.3) -> Image.Image:
    """Top-left to bottom-right blend (mostly vertical)."""
    n = 512
    ramp = Image.new("RGB", (n, n))
    px = ramp.load()
    for y in range(n):
        for x in range(0, n, 8):
            t = min(1.0, max(0.0, ((1 - diagonal) * y + diagonal * x) / n))
            t = t * t * (3 - 2 * t)  # smoothstep: a soft, even fall-off
            c = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
            for dx in range(8):
                px[x + dx, y] = c
    return ramp.resize((size, size), Image.BICUBIC)


def draw(S: int, small: bool = False) -> Image.Image:
    """An opaque S×S square. `small` drops the glow and ripples and enlarges the moon."""
    bg = _gradient(S, BG_TOP, BG_BOTTOM)

    cx, cy = S * 0.5, S * (0.5 if small else 0.43)
    r = S * (0.31 if small else 0.235)

    if not small:
        glow = Image.new("L", (S, S), 0)
        g = r * 1.9
        ImageDraw.Draw(glow).ellipse((cx - g, cy - g, cx + g, cy + g), fill=70)
        glow = glow.filter(ImageFilter.GaussianBlur(S * 0.08))
        bg = Image.composite(Image.new("RGB", (S, S), GLOW), bg, glow)

    disc = Image.new("L", (S, S), 0)
    ImageDraw.Draw(disc).ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    cut = Image.new("L", (S, S), 0)
    ox, oy = cx + r * 0.46, cy - r * 0.34
    k = 0.86 if small else 0.9
    ImageDraw.Draw(cut).ellipse((ox - r * k, oy - r * k, ox + r * k, oy + r * k), fill=255)
    moon = ImageChops.subtract(disc, cut)

    if not small:
        halo = moon.filter(ImageFilter.GaussianBlur(S * 0.025)).point(lambda v: int(v * 0.55))
        bg = Image.composite(Image.new("RGB", (S, S), (170, 205, 255)), bg, halo)

    shade = Image.new("RGB", (S, S))
    top_y, bottom_y = int(cy - r), int(cy + r)
    sd = ImageDraw.Draw(shade)
    for y in range(S):
        t = min(1.0, max(0.0, (y - top_y) / max(1, bottom_y - top_y)))
        sd.line([(0, y), (S, y)], fill=tuple(int(MOON_TOP[i] + (MOON_BOTTOM[i] - MOON_TOP[i]) * t) for i in range(3)))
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
