#!/usr/bin/env python3
"""Generate the Lowbridge app icon (original artwork, no trademarks): a low arch bridge with a route line through it.

Usage: python3 scripts/release/make_icon.py   (needs Pillow). Writes the three 1024x1024 opaque sRGB PNGs
(light, dark, tinted) into app/Lowbridge/Lowbridge/Assets.xcassets/AppIcon.appiconset/. Xcode derives every other size.
"""
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parents[2] / "app/Lowbridge/Lowbridge/Assets.xcassets/AppIcon.appiconset"
S, SS = 1024, 4  # final size, supersampling


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def draw(bg_top, bg_bot, arch, road, route, name):
    n = S * SS
    img = Image.new("RGB", (n, n))
    px = ImageDraw.Draw(img)
    for y in range(n):  # vertical gradient
        px.line([(0, y), (n, y)], fill=lerp(bg_top, bg_bot, y / n))
    k = SS
    # the bridge: a solid span with an arched opening; the route runs under it and out the other side
    px.rounded_rectangle([110 * k, 300 * k, 914 * k, 690 * k], radius=48 * k, fill=arch)
    px.rectangle([110 * k, 300 * k, 914 * k, 360 * k], fill=road)  # deck edge
    cut = lerp(bg_top, bg_bot, 0.62)
    px.ellipse([262 * k, 400 * k, 762 * k, 880 * k], fill=cut)       # the opening (arch)
    px.rectangle([0, 690 * k, n, n], fill=lerp(bg_top, bg_bot, 0.8))  # ground below the span
    px.ellipse([262 * k, 690 * k, 762 * k, 880 * k], fill=lerp(bg_top, bg_bot, 0.8))
    px.line([(130 * k, 780 * k), (420 * k, 780 * k), (560 * k, 740 * k), (760 * k, 740 * k)], fill=route, width=44 * k, joint="curve")
    r = 52 * k
    px.ellipse([880 * k - r, 740 * k - r, 880 * k + r, 740 * k + r], fill=route)
    px.line([(760 * k, 740 * k), (880 * k, 740 * k)], fill=route, width=44 * k)
    img = img.resize((S, S), Image.LANCZOS).convert("RGB")
    img.save(OUT / name, optimize=True)


OUT.mkdir(parents=True, exist_ok=True)
draw((22, 54, 84), (12, 30, 50), (236, 240, 244), (255, 255, 255), (255, 176, 32), "icon-light.png")
draw((8, 14, 22), (4, 8, 14), (150, 170, 190), (200, 210, 220), (255, 176, 32), "icon-dark.png")
draw((0, 0, 0), (0, 0, 0), (255, 255, 255), (255, 255, 255), (170, 170, 170), "icon-tinted.png")
print("wrote", [p.name for p in sorted(OUT.glob("*.png"))])
