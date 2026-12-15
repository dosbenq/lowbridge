"""TomTom Orbis v2 vector flow tile client and a small hand-written MVT decoder (LB-195).

The API key is read from a file at call time and sent in a header, never in a URL, a log line
or an error message. Every network call is counted in data/lb195/calls.txt (count only).
"""
import gzip
import math
import struct
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

KEY_FILE = Path.home() / ".config/lowbridge/tomtom.key"
OUT = Path("data/lb195")
TILES = OUT / "tiles"
COUNTER = OUT / "calls.txt"
URL = "https://api.tomtom.com/maps/orbis/traffic/flow/vector/tile/{z}/{x}/{y}"
ATTRS = "tags(road_category,road_subcategory,relative_speed,absolute_speed,openlr,part_of_two_way_road,road_closure)"


def tile_of(lat, lon, z):
    n = 2 ** z
    x = int((lon + 180) / 360 * n)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
    return x, y


def tile_origin_lonlat(z, x, y):
    n = 2 ** z
    lon = x / n * 360 - 180
    lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / n))))
    return lon, lat


def calls_used():
    return int(COUNTER.read_text()) if COUNTER.exists() else 0


def _bump():
    COUNTER.write_text(str(calls_used() + 1))


def fetch(z, x, y, force=False):
    """Return raw (decompressed) tile bytes, cached on disk for the run. One API call per miss."""
    TILES.mkdir(parents=True, exist_ok=True)
    p = TILES / f"{z}_{x}_{y}.mvt"
    if p.exists() and not force:
        return p.read_bytes()
    key = KEY_FILE.read_text().strip()
    req = urllib.request.Request(
        URL.format(z=z, x=x, y=y) + "?apiVersion=2&attributes=" + urllib.parse.quote(ATTRS, safe="(),"),
        headers={"TomTom-Api-Key": key, "Accept": "application/vnd.mapbox-vector-tile",
                 "Accept-Encoding": "gzip"})
    _bump()
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            body = r.read()
            if r.headers.get("Content-Encoding") == "gzip":
                body = gzip.decompress(body)
            hdr = {k: v for k, v in r.headers.items() if k.lower() in ("cache-control", "etag", "tomtom-traffic-data-ids", "content-type")}
    except urllib.error.HTTPError as e:  # never include the request (and so the key) in the message
        raise RuntimeError(f"tile {z}/{x}/{y} failed: HTTP {e.code}") from None
    except Exception as e:
        raise RuntimeError(f"tile {z}/{x}/{y} failed: {type(e).__name__}") from None
    p.write_bytes(body)
    p.with_suffix(".hdr").write_text(repr(hdr))
    return body


# ---- minimal protobuf / MVT decoder -------------------------------------------------

def _varint(b, i):
    r = s = 0
    while True:
        c = b[i]
        i += 1
        r |= (c & 0x7F) << s
        if c < 0x80:
            return r, i
        s += 7


def _fields(b):
    i = 0
    while i < len(b):
        k, i = _varint(b, i)
        f, w = k >> 3, k & 7
        if w == 0:
            v, i = _varint(b, i)
        elif w == 2:
            n, i = _varint(b, i)
            v = b[i:i + n]
            i += n
        elif w == 1:
            v = b[i:i + 8]
            i += 8
        elif w == 5:
            v = b[i:i + 4]
            i += 4
        else:
            raise ValueError("bad wire type")
        yield f, w, v


def _packed(b):
    i = 0
    while i < len(b):
        v, i = _varint(b, i)
        yield v


def _geometry(cmds):
    """Decode MVT command stream into a list of parts (each a list of (x, y) ints)."""
    parts, cur, x, y = [], [], 0, 0
    it = iter(cmds)
    for c in it:
        op, cnt = c & 7, c >> 3
        for _ in range(cnt):
            if op in (1, 2):
                dx, dy = next(it), next(it)
                x += (dx >> 1) ^ -(dx & 1)
                y += (dy >> 1) ^ -(dy & 1)
                if op == 1 and cur:
                    parts.append(cur)
                    cur = []
                cur.append((x, y))
        if op == 7 and cur:
            cur.append(cur[0])
    if cur:
        parts.append(cur)
    return parts


def decode_mvt(data):
    """-> {layer: {"extent": int, "features": [{"type": 1|2|3, "props": dict, "geom": parts}]}}"""
    out = {}
    for f, w, lb in _fields(data):
        if f != 3:
            continue
        name, extent, keys, vals, feats = "", 4096, [], [], []
        for lf, lw, v in _fields(lb):
            if lf == 1:
                name = v.decode()
            elif lf == 2:
                feats.append(v)
            elif lf == 3:
                keys.append(v.decode())
            elif lf == 4:
                val = None
                for vf, vw, vv in _fields(v):
                    if vf == 1:
                        val = vv.decode()
                    elif vf == 2:
                        val = struct.unpack("<f", vv)[0]
                    elif vf == 3:
                        val = struct.unpack("<d", vv)[0]
                    elif vf in (4, 5):
                        val = vv
                    elif vf == 6:
                        val = (vv >> 1) ^ -(vv & 1)
                    elif vf == 7:
                        val = bool(vv)
                vals.append(val)
            elif lf == 5:
                extent = v
        feats_out = []
        for fb in feats:
            typ, tags, geom = 0, [], []
            for ff, fw, v in _fields(fb):
                if ff == 2:
                    tags = list(_packed(v))
                elif ff == 3:
                    typ = v
                elif ff == 4:
                    geom = list(_packed(v))
            props = {keys[tags[i]]: vals[tags[i + 1]] for i in range(0, len(tags) - 1, 2)}
            feats_out.append({"type": typ, "props": props, "geom": _geometry(geom)})
        out[name] = {"extent": extent, "features": feats_out}
    return out


def feature_lonlat(z, x, y, extent, parts):
    """Tile coordinates -> list of [(lon, lat), ...] parts."""
    n = 2 ** z
    res = []
    for p in parts:
        pts = []
        for px, py in p:
            lon = (x + px / extent) / n * 360 - 180
            lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + py / extent) / n))))
            pts.append((lon, lat))
        res.append(pts)
    return res
