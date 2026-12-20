#!/usr/bin/env python3
"""Draws the Worklog app icon and writes Resources/AppIcon.icns.

    python3 tools/make-icon.py            (run from the package root)

Needs:  pip install cairocffi pillow numpy   (and the cairo library: `brew install cairo`)

The picture: a clock made of glass on deep blue. The dim ring is the whole day, the bright arc is
the time tracked so far, and the hands meet where the arc ends. Each part is drawn as its own
layer (shape, shadow, highlight) and the layers are stacked, which is what gives the glass its depth.
"""
import math
import sys

import cairocffi as cairo
import numpy as np
from PIL import Image, ImageFilter

SIZE = 1024
# macOS icon grid: an 824 pt rounded square centred in a 1024 canvas.
BODY = (100, 100, 824, 824)
CORNER = 190
CENTER = (512, 512)
RADIUS = 232      # middle of the ring
RING = 92         # thickness of the ring
HAND = 64         # thickness of the hands
ARC_START = -90   # 12 o'clock (cairo angles: degrees clockwise from 3 o'clock, y pointing down)
ARC_END = 30      # 4 o'clock


def layer(draw):
    """Runs `draw(ctx)` on an empty transparent canvas and returns it as an image."""
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, SIZE, SIZE)
    ctx = cairo.Context(surface)
    ctx.set_antialias(cairo.ANTIALIAS_BEST)
    draw(ctx)
    data = np.frombuffer(surface.get_data(), np.uint8).reshape(SIZE, SIZE, 4).astype(np.float32)
    b, g, r, a = data[..., 0], data[..., 1], data[..., 2], data[..., 3]
    # cairo stores colour multiplied by alpha; Pillow wants it plain.
    with np.errstate(divide="ignore", invalid="ignore"):
        scale = np.where(a > 0, 255.0 / a, 0)
    rgba = np.stack([r * scale, g * scale, b * scale, a], axis=-1).clip(0, 255).astype(np.uint8)
    return Image.fromarray(rgba, "RGBA")


def squircle(ctx, inset=0.0):
    """The icon's body: a rounded square with continuous-looking corners."""
    x, y, w, h = BODY
    x += inset; y += inset; w -= 2 * inset; h -= 2 * inset
    r = CORNER - inset
    k = 0.72 * r   # control distance for a softer corner than a plain arc
    ctx.new_path()
    ctx.move_to(x + r, y)
    ctx.line_to(x + w - r, y)
    ctx.curve_to(x + w - r + k, y, x + w, y + r - k, x + w, y + r)
    ctx.line_to(x + w, y + h - r)
    ctx.curve_to(x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h)
    ctx.line_to(x + r, y + h)
    ctx.curve_to(x + r - k, y + h, x, y + h - r + k, x, y + h - r)
    ctx.line_to(x, y + r)
    ctx.curve_to(x, y + r - k, x + r - k, y, x + r, y)
    ctx.close_path()


def ring_path(ctx, start=0, end=360, width=RING):
    ctx.new_path()
    ctx.set_line_width(width)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.arc(CENTER[0], CENTER[1], RADIUS, math.radians(start), math.radians(end))


def hand_path(ctx, angle, length, width=HAND):
    ctx.new_path()
    ctx.set_line_width(width)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.move_to(*CENTER)
    ctx.line_to(CENTER[0] + math.cos(math.radians(angle)) * length, CENTER[1] + math.sin(math.radians(angle)) * length)


def linear(x0, y0, x1, y1, stops):
    g = cairo.LinearGradient(x0, y0, x1, y1)
    for at, (r, gr, b, a) in stops:
        g.add_color_stop_rgba(at, r, gr, b, a)
    return g


def radial(cx, cy, r, stops):
    g = cairo.RadialGradient(cx, cy, 0, cx, cy, r)
    for at, (rr, gg, bb, a) in stops:
        g.add_color_stop_rgba(at, rr, gg, bb, a)
    return g


def blurred(image, radius):
    return image.filter(ImageFilter.GaussianBlur(radius))


def clipped(image, mask):
    """Keeps only the part of `image` inside `mask` (an image whose alpha is the shape)."""
    out = image.copy()
    alpha = np.asarray(out.getchannel("A"), np.float32) * np.asarray(mask.getchannel("A"), np.float32) / 255.0
    out.putalpha(Image.fromarray(alpha.astype(np.uint8), "L"))
    return out


def shifted(image, dx, dy):
    out = Image.new("RGBA", image.size, (0, 0, 0, 0))
    out.paste(image, (dx, dy))
    return out


def draw_icon():
    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    body_mask = layer(lambda c: (squircle(c), c.set_source_rgba(1, 1, 1, 1), c.fill()))

    # 1. The shadow the icon casts.
    shadow = layer(lambda c: (squircle(c, 6), c.set_source_rgba(0.03, 0.06, 0.25, 0.55), c.fill()))
    canvas.alpha_composite(shifted(blurred(shadow, 22), 0, 16))

    # 2. The body: deep blue, lighter where the light comes from (top left).
    def body(c):
        squircle(c)
        c.set_source(linear(0, 100, 0, 924, [(0, (0.26, 0.60, 1.00, 1)), (0.55, (0.13, 0.36, 0.93, 1)), (1, (0.11, 0.17, 0.66, 1))]))
        c.fill_preserve()
        c.set_source(radial(330, 250, 720, [(0, (0.55, 0.85, 1.0, 0.55)), (0.55, (0.4, 0.7, 1.0, 0.10)), (1, (0.3, 0.5, 1.0, 0))]))
        c.fill_preserve()
        c.set_source(radial(820, 900, 620, [(0, (0.20, 0.05, 0.55, 0.50)), (1, (0.2, 0.05, 0.5, 0))]))
        c.fill()
    canvas.alpha_composite(layer(body))

    # 3. The body's glass edge: a bright rim along the top, a dark one along the bottom.
    def rim(c):
        squircle(c, 3)
        c.set_line_width(6)
        c.set_source(linear(0, 100, 0, 924, [(0, (1, 1, 1, 0.75)), (0.35, (1, 1, 1, 0.12)), (0.7, (0, 0, 0.2, 0.0)), (1, (0, 0, 0.25, 0.35))]))
        c.stroke()
    canvas.alpha_composite(layer(rim))

    # 4. The whole-day ring: a band of clear glass lying on the blue.
    ring_shape = layer(lambda c: (ring_path(c), c.set_source_rgba(1, 1, 1, 1), c.stroke()))
    ring_shadow = layer(lambda c: (ring_path(c), c.set_source_rgba(0.02, 0.05, 0.35, 0.55), c.stroke()))
    canvas.alpha_composite(clipped(shifted(blurred(ring_shadow, 16), 0, 14), body_mask))

    def ring_glass(c):
        ring_path(c)
        c.set_source(linear(250, 230, 780, 800, [(0, (1, 1, 1, 0.42)), (0.5, (1, 1, 1, 0.20)), (1, (1, 1, 1, 0.30))]))
        c.stroke()
    canvas.alpha_composite(layer(ring_glass))

    # Light caught on the glass: bright on the outer top-left edge and the inner bottom-right edge.
    def ring_edges(c):
        c.set_line_cap(cairo.LINE_CAP_BUTT)
        c.new_path(); c.set_line_width(5)
        c.arc(CENTER[0], CENTER[1], RADIUS + RING / 2 - 3, 0, 2 * math.pi)
        c.set_source(linear(250, 230, 780, 800, [(0, (1, 1, 1, 0.95)), (0.45, (1, 1, 1, 0.10)), (1, (1, 1, 1, 0.0))]))
        c.stroke()
        c.new_path(); c.set_line_width(5)
        c.arc(CENTER[0], CENTER[1], RADIUS - RING / 2 + 3, 0, 2 * math.pi)
        c.set_source(linear(250, 230, 780, 800, [(0, (1, 1, 1, 0.0)), (0.55, (1, 1, 1, 0.10)), (1, (1, 1, 1, 0.85))]))
        c.stroke()
    canvas.alpha_composite(blurred(layer(ring_edges), 0.8))

    # 5. The tracked arc and the hands: solid, bright, standing above the ring.
    def solid(c, paint):
        ring_path(c, ARC_START, ARC_END); paint(c); c.stroke()
        hand_path(c, -90, 150); paint(c); c.stroke()
        hand_path(c, ARC_END, 116); paint(c); c.stroke()
    solid_shape = layer(lambda c: solid(c, lambda c: c.set_source_rgba(1, 1, 1, 1)))
    solid_shadow = layer(lambda c: solid(c, lambda c: c.set_source_rgba(0.02, 0.04, 0.32, 0.75)))
    canvas.alpha_composite(clipped(shifted(blurred(solid_shadow, 14), 0, 16), body_mask))
    canvas.alpha_composite(clipped(shifted(blurred(solid_shadow, 3), 0, 4), body_mask))

    white = lambda c: c.set_source(linear(0, 240, 0, 800, [(0, (1, 1, 1, 1)), (1, (0.84, 0.91, 1.0, 1))]))
    canvas.alpha_composite(layer(lambda c: solid(c, white)))

    # A soft shine along the top of the bright parts, and a faint shade along their bottom,
    # so they read as rounded.
    shine = layer(lambda c: (c.set_source(linear(0, 240, 0, 800, [(0, (1, 1, 1, 0.9)), (0.4, (1, 1, 1, 0))])), c.paint()))
    lifted = clipped(shifted(solid_shape, 0, -5), solid_shape)
    shade = Image.new("RGBA", (SIZE, SIZE), (40, 80, 200, 70))
    inner = clipped(shade, solid_shape)
    inner = clipped(inner, Image.eval(shifted(solid_shape, 0, -9), lambda v: 255 - v))
    canvas.alpha_composite(blurred(inner, 3))
    canvas.alpha_composite(clipped(blurred(clipped(shine, lifted), 1.2), solid_shape))

    # 6. A sheen over the top of the whole icon, as if under a pane of glass.
    def sheen(c):
        squircle(c, 3)
        c.clip()
        c.save()
        c.translate(512, 40); c.scale(1.0, 0.52)
        c.set_source(radial(0, 0, 760, [(0, (1, 1, 1, 0.30)), (0.55, (1, 1, 1, 0.10)), (0.85, (1, 1, 1, 0.0)), (1, (1, 1, 1, 0))]))
        c.arc(0, 0, 760, 0, 2 * math.pi)
        c.fill()
        c.restore()
    canvas.alpha_composite(blurred(layer(sheen), 6))

    # 7. The thickness of that pane: a thin line of light just inside the edge.
    def pane(c):
        squircle(c, 16)
        c.set_line_width(3)
        c.set_source(linear(100, 100, 924, 924, [(0, (1, 1, 1, 0.55)), (0.4, (1, 1, 1, 0.05)), (0.75, (1, 1, 1, 0.0)), (1, (1, 1, 1, 0.30))]))
        c.stroke()
    canvas.alpha_composite(blurred(layer(pane), 1.0))
    return canvas


if __name__ == "__main__":
    icon = draw_icon()
    out = sys.argv[1] if len(sys.argv) > 1 else "Resources/AppIcon.icns"
    if out.endswith(".png"):
        icon.save(out)
    else:
        icon.save(out, format="ICNS", sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    print("wrote", out)
