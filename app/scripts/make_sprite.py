"""Add the LB-021 and NAV-11 images to the bundled Protomaps light sprite (1x and 2x), in place.

- night-<shield>: low-glare copies of the road shields (dark body, soft light outline) for the Night drive look.
  Kept in the same sprite under new names: a live sprite swap kept stale images in the simulator (LB-013).
- route-arrow: the arrowhead drawn on the upcoming maneuver of the signature route line.
- NAV-11 (US-20, US-22): `US:US-<n>char` and `US:state-<n>char` shields (the style only had Interstate and a generic one), and the
  map-point glyphs `poi-*` and `oneway` as SDF images (`"sdf": true`), so the style tints them from the Theme tokens in light and
  dark with `icon-color` and gives them a halo, instead of baking one colour into the sprite.
Idempotent: re-running replaces the images it added.
  uv run --no-project --with pillow --with numpy --with scipy python -I app/scripts/make_sprite.py
"""
import json
import math
import pathlib

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

DIR = pathlib.Path(__file__).resolve().parents[1] / "Lowbridge/Lowbridge/MapAssets/sprites"
BODY = {"US:I": (30, 41, 66), "generic_shield": (40, 45, 54), "US:US": (38, 42, 50), "US:state": (34, 48, 60)}
EDGE = (150, 160, 178)
OWNED = ("night-", "US:US-", "US:state-", "poi-")
SHIELD_PREFIXES = ("US:I-", "generic_shield-", "US:US-", "US:state-")
GLYPH, SDF_PX = 18, 8  # logical px of the drawn glyph box; MapLibre reads SDF images as 8 texture px of distance (edge at alpha 0.75)


def night(img, body):
    out = img.copy()
    px = out.load()
    for y in range(out.height):
        for x in range(out.width):
            r, g, b, a = px[x, y]
            t = 1 - (r + g + b) / 765  # white body -> 0, grey outline -> ~0.4
            k = min(1, t * 2.2)
            px[x, y] = tuple(round(body[i] + (EDGE[i] - body[i]) * k) for i in range(3)) + (a,)
    return out


def arrow(size):
    s = size * 4
    im = Image.new("RGBA", (s, s))
    d = ImageDraw.Draw(im)
    tip, base, notch = (s / 2, s * 0.08), s * 0.9, s * 0.66
    pts = [tip, (s / 2 + s * 0.4, base), (s / 2, notch), (s * 0.1, base)]
    d.polygon(pts, fill=(255, 255, 255, 255), outline=(23, 37, 84, 255), width=round(s * 0.06))
    return im.resize((size, size), Image.LANCZOS)


# --- shields ---------------------------------------------------------------------------------------------------------------
def shield(kind, chars, ratio):
    """US route (white shield, black edge) or state route (white oval, black edge) for 1 to 5 characters, drawn at 8x."""
    k = 8 * ratio
    w = {"US:US": [20, 24, 30, 34, 38], "US:state": [19, 23, 31, 34, 38]}[kind][chars - 1]
    h = 21 if kind == "US:US" else 18
    im = Image.new("RGBA", (w * k, h * k))
    d = ImageDraw.Draw(im)
    edge, lw = (20, 20, 20, 255), round(1.6 * k)
    if kind == "US:state":
        d.rounded_rectangle([lw / 2, lw / 2, w * k - lw / 2 - 1, h * k - lw / 2 - 1], radius=h * k * 0.5,
                            fill=(255, 255, 255, 255), outline=edge, width=lw)
    else:  # flat shoulders tapering to a point
        m, W, H = lw / 2, w * k, h * k
        pts = [(m, H * 0.22), (W * 0.2, m), (W * 0.5, H * 0.12), (W * 0.8, m), (W - m, H * 0.22), (W - m, H * 0.62),
               (W * 0.5, H - m), (m, H * 0.62)]
        d.polygon(pts, fill=(255, 255, 255, 255))
        d.line(pts + [pts[0]], fill=edge, width=lw, joint="curve")
    return im.resize((w * ratio, h * ratio), Image.LANCZOS)


# --- SDF glyphs: a 100 x 100 design box, solid = 255, cut-outs = 0 ----------------------------------------------------------
def box(d, x0, y0, x1, y1, S, v=255, r=0):
    d.rounded_rectangle([x0 * S, y0 * S, x1 * S, y1 * S], radius=r * S, fill=v)


def poly(d, S, pts, v=255):
    d.polygon([(x * S, y * S) for x, y in pts], fill=v)


def line(d, S, pts, w):
    d.line([(x * S, y * S) for x, y in pts], fill=255, width=max(1, int(w * S)), joint="curve")


def disc(d, S, cx, cy, r, v=255):
    d.ellipse([(cx - r) * S, (cy - r) * S, (cx + r) * S, (cy + r) * S], fill=v)


def g_fuel(d, S):
    box(d, 16, 8, 60, 92, S, r=5); box(d, 26, 18, 50, 40, S, 0, 2); box(d, 8, 86, 68, 96, S, r=2)
    line(d, S, [(60, 30), (76, 40), (76, 72)], 7); box(d, 70, 24, 82, 34, S, r=2)


def g_parking(d, S):  # a "P" cut out of a rounded square
    box(d, 4, 4, 96, 96, S, r=16)
    box(d, 31, 20, 43, 80, S, 0); disc(d, S, 51, 38, 19, 0); disc(d, S, 52, 38, 8, 255)


def g_ev(d, S):
    box(d, 4, 4, 96, 96, S, r=16)
    poly(d, S, [(56, 12), (28, 54), (46, 54), (40, 88), (72, 44), (54, 44)], 0)


def g_hospital(d, S):
    box(d, 4, 4, 96, 96, S, r=16); box(d, 40, 16, 60, 84, S, 0); box(d, 16, 40, 84, 60, S, 0)


def g_plane(d, S):
    poly(d, S, [(50, 4), (57, 30), (96, 56), (96, 67), (57, 55), (55, 80), (70, 90), (70, 97), (50, 92), (30, 97), (30, 90),
                (45, 80), (43, 55), (4, 67), (4, 56), (43, 30)])


def g_cap(d, S):
    poly(d, S, [(50, 14), (98, 38), (50, 62), (2, 38)]); poly(d, S, [(22, 54), (50, 68), (78, 54), (78, 76), (50, 90), (22, 76)])
    line(d, S, [(92, 42), (92, 72)], 5)


def g_bag(d, S):
    poly(d, S, [(12, 34), (88, 34), (82, 94), (18, 94)])
    d.arc([30 * S, 6 * S, 70 * S, 60 * S], 180, 360, fill=255, width=int(7 * S))


def g_food(d, S):
    for x in (22, 34, 46):
        box(d, x - 2.5, 6, x + 2.5, 44, S)
    box(d, 20, 38, 48, 52, S, r=7); box(d, 31, 48, 37, 94, S)
    poly(d, S, [(68, 6), (82, 12), (82, 54), (72, 54), (72, 94), (64, 94), (64, 10)])


def g_cup(d, S):
    poly(d, S, [(10, 28), (70, 28), (64, 78), (16, 78)]); disc(d, S, 74, 50, 17); disc(d, S, 74, 50, 8, 0)
    box(d, 4, 84, 78, 94, S, r=4); poly(d, S, [(30, 4), (36, 4), (32, 20), (26, 20)])


def g_bed(d, S):
    box(d, 4, 24, 14, 88, S); box(d, 4, 66, 96, 80, S); box(d, 86, 52, 96, 88, S)
    box(d, 20, 40, 44, 56, S, r=6); box(d, 48, 44, 94, 60, S, r=5)


def g_tree(d, S):
    for cx, cy, r in ((50, 32, 26), (30, 52, 22), (70, 52, 22), (50, 56, 22)):
        disc(d, S, cx, cy, r)
    box(d, 44, 60, 56, 96, S)


def g_star(d, S):
    pts = []
    for i in range(10):
        a, r = -math.pi / 2 + i * math.pi / 5, (48 if i % 2 == 0 else 20)
        pts.append((50 + r * math.cos(a), 54 + r * math.sin(a)))
    poly(d, S, pts)


def g_museum(d, S):
    poly(d, S, [(50, 6), (96, 32), (4, 32)])
    for x in (14, 38, 62, 80):
        box(d, x, 40, x + 8, 78, S)
    box(d, 4, 82, 96, 94, S)


def g_train(d, S):
    box(d, 20, 6, 80, 76, S, r=14); box(d, 28, 16, 72, 40, S, 0, 4); disc(d, S, 35, 57, 5, 0); disc(d, S, 65, 57, 5, 0)
    poly(d, S, [(26, 74), (36, 74), (22, 94), (12, 94)]); poly(d, S, [(64, 74), (74, 74), (88, 94), (78, 94)])


def g_dot(d, S):
    disc(d, S, 50, 50, 28)


def g_rest(d, S):  # picnic table
    box(d, 6, 34, 94, 46, S, r=3); line(d, S, [(24, 46), (14, 90)], 8); line(d, S, [(76, 46), (86, 90)], 8)
    box(d, 14, 58, 86, 66, S)


def g_oneway(d, S):  # points right: along the road's drawing direction
    poly(d, S, [(4, 38), (56, 38), (56, 14), (96, 50), (56, 86), (56, 62), (4, 62)])


GLYPHS = {"poi-fuel": g_fuel, "poi-parking": g_parking, "poi-ev": g_ev, "poi-hospital": g_hospital, "poi-plane": g_plane,
          "poi-cap": g_cap, "poi-bag": g_bag, "poi-food": g_food, "poi-cup": g_cup, "poi-bed": g_bed, "poi-tree": g_tree,
          "poi-star": g_star, "poi-museum": g_museum, "poi-train": g_train, "poi-dot": g_dot, "poi-rest": g_rest,
          "oneway": g_oneway}


def sdf(draw, ratio):
    """A signed-distance image of one glyph the way MapLibre reads it: the edge sits at alpha 192, inside is brighter."""
    n, pad, ss = GLYPH * ratio, SDF_PX, 8
    inner = Image.new("L", (n * ss, n * ss), 0)
    draw(ImageDraw.Draw(inner), n * ss / 100)
    big = Image.new("L", ((n + 2 * pad) * ss, (n + 2 * pad) * ss), 0)
    big.paste(inner, (pad * ss, pad * ss))
    mask = np.array(big) >= 128
    sd = np.where(mask, -ndimage.distance_transform_edt(mask), ndimage.distance_transform_edt(~mask)) / ss  # output px, <0 inside
    side = n + 2 * pad
    sd = np.array(Image.fromarray(sd.astype(np.float32)).resize((side, side), Image.BOX))
    a = 255 * (1 - (sd / pad + 0.25))
    return Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), "L")


def build(suffix, ratio):
    png, js = DIR / f"light{suffix}.png", DIR / f"light{suffix}.json"
    sheet, index = Image.open(png).convert("RGBA"), json.loads(js.read_text())
    index = {k: v for k, v in index.items() if not k.startswith(OWNED) and k not in ("route-arrow", "oneway")}
    crop = lambda k: sheet.crop((index[k]["x"], index[k]["y"], index[k]["x"] + index[k]["width"], index[k]["y"] + index[k]["height"]))
    base = {k: crop(k) for k in index if k.startswith(("US:I-", "generic_shield-"))}
    for kind in ("US:US", "US:state"):
        for n in range(1, 6):
            base[f"{kind}-{n}char"] = shield(kind, n, ratio)
    add = dict(base)
    for k, im in base.items():
        add["night-" + k] = night(im, BODY[k.split("-")[0]])
    add = {k: v for k, v in add.items() if k not in index}  # the sheet already holds US:I and generic_shield
    add["route-arrow"] = arrow(22 * ratio)
    cells = [(k, im, False) for k, im in add.items()] + [(k, sdf(fn, ratio), True) for k, fn in GLYPHS.items()]
    top = max(v["y"] + v["height"] for v in index.values())
    width = max(sheet.width, 512 * ratio)
    row_h = max(im.height for _, im, _ in cells)
    x, y, placed = 0, top + 2, []
    for k, im, is_sdf in cells:
        if x + im.width > width:
            x, y = 0, y + row_h + 2
        placed.append((k, im, is_sdf, x, y))
        x += im.width + 2
    out = Image.new("RGBA", (width, y + row_h + 2))
    out.paste(sheet.crop((0, 0, sheet.width, top)), (0, 0))
    for k, im, is_sdf, px, py in placed:
        if is_sdf:  # white glyph, alpha = the distance field
            rgba = Image.new("RGBA", im.size, (255, 255, 255, 0))
            rgba.putalpha(im)
            out.paste(rgba, (px, py))
        else:
            out.paste(im, (px, py))
        index[k] = {"x": px, "y": py, "width": im.width, "height": im.height, "pixelRatio": ratio}
        if is_sdf:
            index[k]["sdf"] = True
    out.save(png, optimize=True)
    js.write_text(json.dumps(index, separators=(",", ":"), sort_keys=True))


if __name__ == "__main__":
    build("", 1)
    build("@2x", 2)
