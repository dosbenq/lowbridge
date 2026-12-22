"""Build glyph range 512-767 for the bundled Noto Sans stacks from glyphs the bundle already has (NAV-11, US-22).

The bundle carries ranges 0-255, 256-511 and 8192-8447 only. Hawaiian place names use the okina (U+02BB, "Hawai'i", "O'ahu") and
Alaska Native and Navajo names use modifier apostrophes (U+02BC); those sit in 512-767, so MapLibre dropped them. The okina is
typographically a reversed comma quotation mark, so the new range holds U+02BB and U+02BD as copies of U+2018 and U+02BC, U+02BE,
U+02BF as copies of U+2019/U+2018: same shapes, same advance, no download. Run from the repo root:
  python3 scripts/nav11/make_glyph_range.py
"""
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2] / "app/Lowbridge/Lowbridge/MapAssets/glyphs"


def varint(b, i):
    n, shift = 0, 0
    while True:
        c = b[i]; i += 1
        n |= (c & 0x7F) << shift
        if not c & 0x80:
            return n, i
        shift += 7


def enc(n):
    out = bytearray()
    while True:
        c = n & 0x7F; n >>= 7
        out.append(c | (0x80 if n else 0))
        if not n:
            return bytes(out)


def fields(b):
    i = 0
    while i < len(b):
        key, i = varint(b, i)
        f, t = key >> 3, key & 7
        if t == 0:
            v, i = varint(b, i)
        elif t == 2:
            n, i = varint(b, i); v = b[i:i + n]; i += n
        else:
            raise ValueError(t)
        yield f, t, v


def field(f, t, v):
    if t == 0:
        return enc(f << 3) + enc(v)
    return enc(f << 3 | 2) + enc(len(v)) + v


for font in ("NotoSansRegular", "NotoSansMedium"):
    src = (ROOT / font / "8192-8447.pbf").read_bytes()
    stack = next(v for f, t, v in fields(src) if f == 1)
    name = next(v for f, t, v in fields(stack) if f == 1)
    glyphs = {}
    for f, t, v in fields(stack):
        if f == 3:
            gid = next(x for ff, tt, x in fields(v) if ff == 1)
            glyphs[gid] = v
    copies = {0x2BB: 0x2018, 0x2BD: 0x2018, 0x2BC: 0x2019, 0x2BE: 0x2019, 0x2BF: 0x2018}
    body = field(1, 2, name) + field(2, 2, b"512-767")
    for new, old in sorted(copies.items()):
        g = glyphs[old]
        parts = b"".join(field(f, t, new if f == 1 else v) for f, t, v in fields(g))
        body += field(3, 2, parts)
    (ROOT / font / "512-767.pbf").write_bytes(field(1, 2, body))
    print(font, "512-767.pbf", len(body))
