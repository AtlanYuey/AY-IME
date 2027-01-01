"""The AY-IME mark: a flat A and a ring that passes behind its top and in front of its legs.

Solid colours and even strokes, no shading; a gap shows which one is in front. The settings
page (index.html, #app-icon) and the keyboard (AppMark in CandidateBar.swift) draw the same
shapes with the same numbers."""
from dataclasses import dataclass

from PIL import Image, ImageChops, ImageDraw
from shapely import affinity
from shapely.geometry import LineString, Point, Polygon, box
from shapely.ops import unary_union


@dataclass(frozen=True)
class Shape:
    """In a square of 1024: the A from its top to its feet, and the ring around it."""
    top: float
    foot: float
    half: float      # from the middle to the centre of a foot
    stroke: float
    cy: float
    rx: float
    ry: float
    ring: float      # its stroke
    gap: float


LARGE = Shape(286, 752, 206, 96, 580, 318, 104, 54, 20)
SMALL = Shape(214, 822, 268, 132, 596, 404, 134, 78, 34)      # up to 40 px: larger and bolder
TINY = Shape(196, 836, 268, 146, 604, 418, 146, 104, 40)      # 16 and 20 px without a background

#          background  A          ring
DARK = ("#101B2E", "#3B9BFF", "#E8F2FF")
LIGHT = ("#F4F8FE", "#1778FF", "#0F2A52")
TINTED = ("#1C1C1E", "#B4B4B8", "#FFFFFF")   # iOS colours this one itself


def _mark(s: Shape):
    q = {"quad_segs": 48}
    a = LineString([(512 - s.half, s.foot), (512, s.top), (512 + s.half, s.foot)]).buffer(s.stroke / 2, **q)
    a = a.buffer(14, **q).buffer(-14, **q)      # the inner corner, too
    line = affinity.translate(affinity.scale(Point(0, 0).buffer(1, quad_segs=200), s.rx, s.ry, origin=(0, 0)), 512, s.cy)
    ring = line.exterior.buffer(s.ring / 2, quad_segs=32)
    front = ring.intersection(box(-512, s.cy, 1536, 1536))
    inside = Polygon([(512 - s.half, s.foot), (512, s.top), (512 + s.half, s.foot)])
    back = ring.intersection(box(-512, -512, 1536, s.cy)).difference(unary_union([a.buffer(s.gap, **q), inside]))
    return a.difference(front.buffer(s.gap, **q)), unary_union([front, back])


def outline(s: Shape, offset: float = 0):
    """The A and the ring as the paths of a vector graphic."""
    def data(shape) -> str:
        rings = [r for p in getattr(shape, "geoms", [shape]) for r in (p.exterior, *p.interiors)]
        return "".join("M" + "L".join(f"{x + offset:.1f},{y + offset:.1f}" for x, y in r.simplify(0.25).coords[:-1]) + "z" for r in rings)
    return [data(part) for part in _mark(s)]


def _fill(shape, px: int, scale: float) -> Image.Image:
    k = 8 if px <= 256 else 4
    z = px * k / 1024
    mask = Image.new("L", (px * k, px * k), 0)
    draw = ImageDraw.Draw(mask)
    for p in getattr(shape, "geoms", [shape]):
        for i, r in enumerate([p.exterior, *p.interiors]):
            draw.polygon([(((x - 512) * scale + 512) * z, ((y - 512) * scale + 512) * z) for x, y in r.coords], fill=0 if i else 255)
    return mask.resize((px, px), Image.BOX)


def mark(px: int, shape: Shape, colours, scale: float = 1) -> Image.Image:
    """Without a background."""
    out = Image.new("RGBA", (px, px), colours[2] + "00")
    a, ring = _mark(shape)
    for part, colour in ((a, colours[1]), (ring, colours[2])):
        layer = Image.new("RGBA", (px, px), colour)
        layer.putalpha(_fill(part, px, scale))
        out = Image.alpha_composite(out, layer)
    return out


def tile(px: int, shape: Shape, colours, inset: float = 0, radius: float = 0) -> Image.Image:
    """On its background; with rounded corners when `radius` is given (both as a share of the size)."""
    out = Image.new("RGBA", (px, px), colours[0])
    out = Image.alpha_composite(out, mark(px, shape, colours, 1 - 2 * inset))
    if radius:
        k = 8
        m = Image.new("L", (px * k, px * k), 0)
        ImageDraw.Draw(m).rounded_rectangle((inset * px * k, inset * px * k, (1 - inset) * px * k - 1, (1 - inset) * px * k - 1),
                                            radius * px * k, fill=255)
        out.putalpha(ImageChops.multiply(out.getchannel("A"), m.resize((px, px), Image.BOX)))
    return out
