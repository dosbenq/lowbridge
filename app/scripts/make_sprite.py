"""Add the LB-021 images to the bundled Protomaps light sprite (1x and 2x), in place.

- night-<shield>: low-glare copies of the 10 road shields (dark body, soft light outline) for the Night drive look.
  Kept in the same sprite under new names: a live sprite swap kept stale images in the simulator (LB-013).
- route-arrow: the arrowhead drawn on the upcoming maneuver of the signature route line.
Idempotent: re-running replaces the images it added.
  uv run --no-project --with pillow python -I app/scripts/make_sprite.py
"""
import json
import pathlib

from PIL import Image, ImageDraw

DIR = pathlib.Path(__file__).resolve().parents[1] / "Lowbridge/Lowbridge/MapAssets/sprites"
BODY = {"US:I": (30, 41, 66), "generic_shield": (40, 45, 54)}  # interstate navy, other routes slate
EDGE = (150, 160, 178)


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
    pts = [tip, (s * 0.9, base), (s / 2, notch), (s * 0.1, base)]
    d.polygon(pts, fill=(255, 255, 255, 255), outline=(23, 37, 84, 255), width=round(s * 0.06))
    return im.resize((size, size), Image.LANCZOS)


def build(suffix, ratio):
    png, js = DIR / f"light{suffix}.png", DIR / f"light{suffix}.json"
    sheet, index = Image.open(png).convert("RGBA"), json.loads(js.read_text())
    index = {k: v for k, v in index.items() if not k.startswith("night-") and k != "route-arrow"}
    shields = [k for k in index if k.startswith(("US:I-", "generic_shield-"))]
    add = {"night-" + k: night(sheet.crop((index[k]["x"], index[k]["y"], index[k]["x"] + index[k]["width"],
                                           index[k]["y"] + index[k]["height"])), BODY[k.split("-")[0]])
           for k in shields}
    add["route-arrow"] = arrow(22 * ratio)
    top = max(v["y"] + v["height"] for v in index.values())
    width = max(sheet.width, sum(im.width for im in add.values()) // 2 + 64)
    row_h = max(im.height for im in add.values())
    out = Image.new("RGBA", (width, top + 2 * row_h + 4))
    out.paste(sheet.crop((0, 0, sheet.width, top)), (0, 0))
    x, y = 0, top + 2
    for name, im in add.items():
        if x + im.width > width:
            x, y = 0, y + row_h + 2
        out.paste(im, (x, y))
        index[name] = {"x": x, "y": y, "width": im.width, "height": im.height, "pixelRatio": ratio}
        x += im.width + 2
    out.save(png, optimize=True)
    js.write_text(json.dumps(index, separators=(",", ":"), sort_keys=True))


if __name__ == "__main__":
    build("", 1)
    build("@2x", 2)
