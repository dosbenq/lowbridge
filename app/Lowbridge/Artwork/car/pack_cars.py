"""Turns the renders of cars.py into the app's image sets: crops them round the marker, keeps the shadow soft and inside the picture, and adds
a faint light edge so a dark car stays readable on the dark map. Day and night renders become the light and dark versions of one image.

  python3 pack_cars.py RENDER_DIR ../../Lowbridge/Assets.xcassets/Cars        (needs Pillow)
"""
import json, os, sys
from PIL import Image, ImageChops, ImageFilter

CROP = {"chase": 288, "top": 264}  # pixels at 3x (96 and 88 points), the marker's middle in the centre
SHADOW = .70

def crop(im, n):
    o = (im.width - n) // 2
    return im.crop((o, o, o + n, o + n))

def pack(car, mask, n, edge=.55):
    car, mask = crop(car.convert("RGBA"), n), crop(mask, n)
    inner = Image.new("L", (n, n), 0); m = n // 9
    inner.paste(255, (m, m, n - m, n - m)); inner = inner.filter(ImageFilter.GaussianBlur(m / 2.4))  # the shadow fades out before the picture ends
    sh = ImageChops.multiply(ImageChops.multiply(car.getchannel("A"), inner), ImageChops.invert(mask)).point(lambda a: int(a * SHADOW))
    shadow = Image.new("RGBA", (n, n), (8, 10, 18, 0)); shadow.putalpha(sh)
    grown = mask.filter(ImageFilter.GaussianBlur(1.6)).point(lambda a: min(255, int(a * 2.6)))
    rim = Image.new("RGBA", (n, n), (255, 255, 255, 0)); rim.putalpha(grown.point(lambda a: int(a * edge)))
    body = car.copy(); body.putalpha(mask)
    return Image.alpha_composite(Image.alpha_composite(shadow, rim), body)

if __name__ == "__main__":
    src, dst = sys.argv[1:]
    info = {"info": {"author": "xcode", "version": 1}}
    os.makedirs(dst, exist_ok=True); json.dump(info, open(f"{dst}/Contents.json", "w"), indent=2)
    for f in sorted(os.listdir(src)):
        if not f.endswith("-day.png"): continue
        kind, view, color, _ = f[:-4].split("-"); n = CROP[view]
        mask = Image.open(f"{src}/{kind}-{view}-mask.png").convert("RGBA").getchannel("A")
        name = f"{kind}-{view}-{color}"; d = f"{dst}/{name}.imageset"; os.makedirs(d, exist_ok=True)
        images = []
        for mode in ("day", "night"):
            p = f"{src}/{name}-{mode}.png"
            if not os.path.exists(p): continue
            out = f"{name}-{mode}@3x.png"; pack(Image.open(p), mask, n).save(f"{d}/{out}", optimize=True)
            e = {"filename": out, "idiom": "universal", "scale": "3x"}
            if mode == "night": e["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
            images.append(e)
        json.dump({"images": images, **info}, open(f"{d}/Contents.json", "w"), indent=2)
