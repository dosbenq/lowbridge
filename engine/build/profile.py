"""Curvature and gradient profiles (graph.md 1.3). Both are computed per OSM way (so they run through graph nodes
inside a way) on a resampled polyline, then cut into the kept road pieces and directed edges.

Curvature: circle through the points 30 m behind / at / 30 m ahead on a 10 m resample, smoothed over 3 samples, read
at each shape point. One i8 per GEOMETRY record, in the order the shape is stored (flag bit 0 = reverse and negate).
Gradient: elevation from AWS Terrain Tiles (terrarium, z12, about 31 m/px) every 30 m along the way; the slope over a
150 m window centred on each 50 m step of an edge (bridges and tunnels: the whole way). One i8 per step, in travel order.
"""
import math
import urllib.request
import zlib
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from pathlib import Path

import numpy as np

R = 6371008.8
K0, KMAX, NCODE = 1 / 1000, 1 / 10, 127           # curvature codes: |c| 1..127 = radius 1000 m .. 10 m, log scale
RATIO = (KMAX / K0) ** (1 / (NCODE - 1))
STEP_M, BLOCK, UNKNOWN, PCT_UNIT = 50, 64, -128, 0.5
CURV_SP, DEM_SP, WIN_M, KEY = 10.0, 30.0, 75.0, 1e7
Z = 12
URL = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"


def quant_curvature(k):
    """Signed 1/m (positive = right) -> i8. 0 = straighter than a 1000 m radius."""
    a = np.abs(k)
    c = np.clip(np.rint(np.log(np.maximum(a, 1e-12) / K0) / math.log(RATIO)) + 1, 1, NCODE)
    return (np.sign(k) * np.where(a < K0 / math.sqrt(RATIO), 0, c)).astype(np.int8)


def dequant_curvature(q):
    q = np.asarray(q, np.int64)
    return np.sign(q) * np.where(q == 0, 0.0, K0 * RATIO ** (np.abs(q) - 1.0))


def steps_per_edge(length_dm):
    return np.maximum(1, (np.asarray(length_dm, np.int64) + 499) // (STEP_M * 10))


# ---- elevation ---------------------------------------------------------------------------------------------
def _png_rgb(data):
    """Decode an 8-bit non-interlaced RGB/RGBA PNG to (h, w, 3) uint8 (no Pillow dependency)."""
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    pos, idat, hdr = 8, [], None
    while pos < len(data):
        n = int.from_bytes(data[pos:pos + 4], "big")
        kind, body = data[pos + 4:pos + 8], data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            hdr = (int.from_bytes(body[:4], "big"), int.from_bytes(body[4:8], "big"), body[8], body[9], body[12])
        elif kind == b"IDAT":
            idat.append(body)
        pos += 12 + n
    w, h, depth, ctype, interlace = hdr
    assert depth == 8 and ctype in (2, 6) and interlace == 0, "terrarium tiles are 8-bit RGB(A), not interlaced"
    bpp = 3 if ctype == 2 else 4
    raw = np.frombuffer(zlib.decompress(b"".join(idat)), np.uint8).reshape(h, 1 + w * bpp)
    out = np.zeros((h, w * bpp), np.uint8)
    prev = np.zeros(w * bpp, np.uint8)
    for r in range(h):
        f, line = raw[r, 0], raw[r, 1:].astype(np.int64)
        if f == 0:
            cur = line
        elif f == 1:                                    # Sub: running sum along each colour channel
            cur = (np.cumsum(line.reshape(w, bpp), axis=0) & 255).reshape(-1)
        elif f == 2:                                    # Up
            cur = line + prev
        else:                                           # Average / Paeth: sequential in x
            cur = line.copy()
            p = prev.astype(np.int64)
            for i in range(w * bpp):
                a = cur[i - bpp] if i >= bpp else 0
                if f == 3:
                    cur[i] += (a + p[i]) >> 1
                else:
                    c = p[i - bpp] if i >= bpp else 0
                    pa, pb, pc = abs(p[i] - c), abs(a - c), abs(a + p[i] - 2 * c)
                    cur[i] += a if pa <= pb and pa <= pc else p[i] if pb <= pc else c
                cur[i] &= 255
        out[r] = prev = (cur & 255).astype(np.uint8)
    return out.reshape(h, w, bpp)[:, :, :3]


def _tile_dm(path):
    rgb = _png_rgb(Path(path).read_bytes()).astype(np.float64)
    return np.rint(((rgb[..., 0] * 256 + rgb[..., 1] + rgb[..., 2] / 256) - 32768) * 10).astype(np.int16)


def _pixels(lat, lon):
    n = 2.0 ** Z * 256
    return (lon + 180) / 360 * n - 0.5, (1 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2 * n - 0.5


class Dem:
    """Terrarium tiles at z12 in <root>/12/<x>/<y>.png. Tiles that are missing sample as NaN."""

    def __init__(self, root, xs, ys, fetch=False, workers=16):
        self.root, self.downloaded = Path(root), 0
        px, py = _pixels(ys * 1e-7, xs * 1e-7)
        ix, iy = np.floor(px).astype(np.int64), np.floor(py).astype(np.int64)
        need = np.unique(np.concatenate([((ix + a) >> 8) * 4096 + ((iy + b) >> 8) for a in (0, 1) for b in (0, 1)]))
        need = [(int(t) // 4096, int(t) % 4096) for t in need]
        if fetch:
            self.downloaded = self._fetch([t for t in need if not self._path(*t).exists()], workers)
        have = [t for t in need if self._path(*t).exists()]
        self.requested, self.tiles = len(need), len(have)
        if not have:
            self.grid = None
            return
        self.x0, self.y0 = min(t[0] for t in have), min(t[1] for t in have)
        self.grid = np.full((max(t[1] for t in have) - self.y0 + 1, max(t[0] for t in have) - self.x0 + 1), -1, np.int32)
        with ProcessPoolExecutor() as ex:
            data = list(ex.map(_tile_dm, [self._path(*t) for t in have], chunksize=16))
        self.data = np.stack(data)
        for k, (x, y) in enumerate(have):
            self.grid[y - self.y0, x - self.x0] = k

    def _path(self, x, y):
        return self.root / str(Z) / str(x) / f"{y}.png"

    def _fetch(self, tiles, workers):
        def get(t):
            for attempt in range(4):
                try:
                    b = urllib.request.urlopen(URL.format(z=Z, x=t[0], y=t[1]), timeout=30).read()
                    p = self._path(*t)
                    p.parent.mkdir(parents=True, exist_ok=True)
                    p.write_bytes(b)
                    return len(b)
                except Exception:
                    if attempt == 3:
                        return 0
        with ThreadPoolExecutor(workers) as ex:
            return sum(ex.map(get, tiles))

    def sample(self, lat, lon):
        """Bilinear elevation in metres (float32, NaN where a tile is missing)."""
        px, py = _pixels(lat, lon)
        ix, iy = np.floor(px).astype(np.int64), np.floor(py).astype(np.int64)
        fx, fy = (px - ix).astype(np.float32), (py - iy).astype(np.float32)

        def at(x, y):
            ty, tx = (y >> 8) - self.y0, (x >> 8) - self.x0
            ok = (ty >= 0) & (ty < self.grid.shape[0]) & (tx >= 0) & (tx < self.grid.shape[1])
            k = np.where(ok, self.grid[np.clip(ty, 0, self.grid.shape[0] - 1), np.clip(tx, 0, self.grid.shape[1] - 1)], -1)
            v = self.data[np.maximum(k, 0), y & 255, x & 255].astype(np.float32) / 10
            return np.where(k >= 0, v, np.float32(np.nan))
        return ((1 - fy) * ((1 - fx) * at(ix, iy) + fx * at(ix + 1, iy))
                + fy * ((1 - fx) * at(ix, iy + 1) + fx * at(ix + 1, iy + 1)))


# ---- profiles ----------------------------------------------------------------------------------------------
def _resample(cum, xs, ys, ws, we, spacing):
    """Points at most `spacing` m apart along each way (vertex range ws..we-1) -> way, distance, lat, lon, first, n."""
    L = cum[we - 1] - cum[ws]
    n = np.maximum(2, np.ceil(L / spacing).astype(np.int64) + 1)
    first = np.cumsum(n) - n
    way = np.repeat(np.arange(len(ws)), n)
    d = L[way] * (np.arange(n.sum()) - first[way]) / (n[way] - 1)
    t = cum[ws][way] + d
    j = np.clip(np.searchsorted(cum, t, "right") - 1, ws[way], we[way] - 2)
    f = np.clip((t - cum[j]) / np.maximum(cum[j + 1] - cum[j], 1e-9), 0, 1)
    return way, d, (ys[j] + (ys[j + 1] - ys[j]) * f) * 1e-7, (xs[j] + (xs[j + 1] - xs[j]) * f) * 1e-7, first, n


def _curvature(way, lat, lon, first, n):
    """Signed curvature (1/m, positive = right of travel) at each resampled point."""
    i = np.arange(len(way))
    lo = first[way]
    hi = lo + n[way] - 1
    a, c = np.maximum(i - 3, lo), np.minimum(i + 3, hi)
    x = np.radians(lon - lon[lo]) * R * np.cos(np.radians(lat[lo]))   # metres, local to the way
    y = np.radians(lat - lat[lo]) * R
    ux, uy, vx, vy = x - x[a], y - y[a], x[c] - x, y[c] - y
    la, lb, lc = np.hypot(ux, uy), np.hypot(vx, vy), np.hypot(x[c] - x[a], y[c] - y[a])
    k = np.where((la < 5) | (lb < 5), 0.0, -2 * (ux * vy - uy * vx) / np.maximum(la * lb * lc, 1e-9))
    k = np.where(i == lo, k[np.minimum(i + 1, hi)], np.where(i == hi, k[np.maximum(i - 1, lo)], k))
    return (k[np.maximum(i - 1, lo)] + k + k[np.minimum(i + 1, hi)]) / 3


def build(dem, cum, xs, ys, ws, we, deck, gidx, way_of, pa, plen, e_p, e_b, pw, length_dm, chunk=40000):
    """-> curvature i8 per shape point (parallel to GEOMETRY), gradient i8 per edge step, gradient index u32 per
    BLOCK edges (both None without elevation). `deck` marks bridge / tunnel ways."""
    G, m = len(gidx), len(e_p)
    curv = np.zeros(G, np.int8)
    nst = steps_per_edge(length_dm)
    off = np.cumsum(nst) - nst
    grad = np.full(int(nst.sum()), UNKNOWN, np.int8) if dem is not None and dem.grid is not None else None
    ew = pw[e_p]
    eo = np.argsort(ew, kind="stable")
    gway = way_of[gidx]
    for w0 in range(0, len(ws), chunk):
        w1 = min(w0 + chunk, len(ws))
        s, e = ws[w0:w1], we[w0:w1]
        g0, g1 = np.searchsorted(gway, [w0, w1])
        if g1 > g0:                                       # curvature at shape points
            way, d, lat, lon, first, n = _resample(cum, xs, ys, s, e, CURV_SP)
            k = _curvature(way, lat, lon, first, n)
            q = gway[g0:g1] - w0
            curv[g0:g1] = quant_curvature(np.interp(q * KEY + cum[gidx[g0:g1]] - cum[s][q], way * KEY + d, k))
        if grad is None:
            continue
        way, d, lat, lon, first, n = _resample(cum, xs, ys, s, e, DEM_SP)
        z = dem.sample(lat, lon)
        zkey = way * KEY + d
        a, b = np.searchsorted(ew[eo], [w0, w1])
        sel = eo[a:b]
        cnt = nst[sel]
        E = np.repeat(sel, cnt)
        j = np.arange(len(E)) - np.repeat(np.cumsum(cnt) - cnt, cnt)
        p = e_p[E]
        pl = plen[p]
        lo_s = STEP_M * j
        sc = np.clip((lo_s + np.minimum(lo_s + STEP_M, pl)) / 2, 0, pl)
        wl = pw[p] - w0
        x = cum[pa[p]] - cum[s][wl] + np.where(e_b[E], pl - sc, sc)
        Lw = (cum[e - 1] - cum[s])[wl]
        dk = deck[w0:w1][wl]
        lo = np.where(dk, 0, np.clip(x - WIN_M, 0, Lw))
        hi = np.where(dk, Lw, np.clip(x + WIN_M, 0, Lw))
        pct = (np.interp(wl * KEY + hi, zkey, z) - np.interp(wl * KEY + lo, zkey, z)) / np.maximum(hi - lo, 1e-9) * 100
        pct = np.where(hi - lo >= np.where(dk, 150, 40), np.where(e_b[E], -pct, pct), np.nan)
        q = np.where(np.isnan(pct), UNKNOWN, np.clip(np.rint(np.nan_to_num(pct) / PCT_UNIT), -127, 127))
        grad[off[E] + j] = q.astype(np.int8)
    return curv, grad, (off[::BLOCK].astype(np.uint32) if grad is not None else None)
