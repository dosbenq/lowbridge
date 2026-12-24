"""Turns the renders of render_cars.py into the app's image sets: crops them round the car, keeps the shadow inside the picture, and adds
a thin light rim so a dark car stays readable on the dark map and a pale one on the light map.

  python3 pack_cars.py RENDER_DIR ../../Lowbridge/Assets.xcassets/Cars        (needs Pillow)
"""
import json, os, sys
from PIL import Image, ImageChops, ImageFilter

src, dst = sys.argv[1:]
CROP = {"chase": 264, "top": 240}  # pixels at 3x: 88 and 80 points, the car's middle in the centre
info = {"info": {"author": "xcode", "version": 1}}
os.makedirs(dst, exist_ok=True)
json.dump(info, open(f"{dst}/Contents.json", "w"), indent=2)

def crop(im, n):
    o = (im.width - n) // 2
    return im.crop((o, o, o + n, o + n))

for f in sorted(os.listdir(src)):
    if not f.endswith(".png") or f.endswith("-mask.png"): continue
    kind, view, color = f[:-4].split("-")
    n = CROP[view]
    car = crop(Image.open(f"{src}/{f}").convert("RGBA"), n)
    mask = crop(Image.open(f"{src}/{kind}-{view}-mask.png").convert("RGBA"), n).getchannel("A")
    # the shadow fades out before the picture ends
    inner = Image.new("L", (n, n), 0); m = n // 8
    inner.paste(255, (m, m, n - m, n - m)); inner = inner.filter(ImageFilter.GaussianBlur(m / 2.6))
    car.putalpha(ImageChops.lighter(ImageChops.multiply(car.getchannel("A"), inner), mask))
    # the rim: the car's outline grown by about a point, under the car and over its shadow
    grown = mask.filter(ImageFilter.GaussianBlur(2.2)).point(lambda a: min(255, int(a * 4.2)))
    rim = Image.new("RGBA", (n, n), (255, 255, 255, 0)); rim.putalpha(grown.point(lambda a: int(a * .92)))
    shadow = car.copy(); shadow.putalpha(ImageChops.multiply(car.getchannel("A"), ImageChops.invert(mask)))
    body = car.copy(); body.putalpha(mask)
    out = Image.alpha_composite(Image.alpha_composite(shadow, rim), body)
    name = f"{kind}-{view}-{color}"
    d = f"{dst}/{name}.imageset"; os.makedirs(d, exist_ok=True)
    out.save(f"{d}/{name}@3x.png", optimize=True)
    json.dump({"images": [{"filename": f"{name}@3x.png", "idiom": "universal", "scale": "3x"}], **info}, open(f"{d}/Contents.json", "w"), indent=2)
