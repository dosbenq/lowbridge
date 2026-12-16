"""WW-5 spike: cut a .graph into two levels of cells, stitch the cells a trip needs, and compare the route with the whole graph.

Design: docs/interfaces/graph_cells.md. Result: results/ww/WW-5.md.

  python scripts/ww/graph_cells.py build   --graph data/lb082/north-carolina.graph --out data/ww5
  python scripts/ww/graph_cells.py eval    --graph data/lb082/north-carolina.graph --cells data/ww5 --trips tests/rq/trips500.json --out data/ww5/eval

Prototype only (Python, numpy, scipy). The router on both sides is the same plain Dijkstra on `weight_ms`: no turn costs, no turn
restrictions, no vehicle limits. That is deliberate: the question is whether cutting and stitching changes the answer, so the
two sides must differ in nothing but the cut.
"""
import argparse
import json
import lzma
import math
import struct
import sys
import time
from collections import Counter
from pathlib import Path

import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import dijkstra
from scipy.spatial import cKDTree

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tests.graphfile import Graph  # noqa: E402

NONE = 0xFFFFFFFF
EDGE_DT = np.dtype([("t", "<u4"), ("w", "<u4"), ("len", "<u4"), ("gf", "<u4"), ("attr", "<u4"), ("label", "<u4"),
                    ("gc", "<u2"), ("flags", "<u2"), ("rc", "u1"), ("sp", "u1"), ("r", "<u2")])
FEATURE_DT = np.dtype([("edge", "<u4"), ("detail", "<u4"), ("frac", "<u2"), ("type", "u1"), ("dir", "u1")])
TR_DT = np.dtype([("first", "<u4"), ("count", "u1"), ("applies", "u1"), ("exc", "<u2"), ("cond", "<u4")])
LOCAL_ZOOM, HW_ZOOM = 10, 6
# class names for reports
CLASSES = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service"]


# ---------------------------------------------------------------- tiles

def tile_xy(lat, lon, z):
    """Web Mercator (slippy map) tile of WGS84 degrees; arrays or scalars."""
    n = 2 ** z
    lat = np.asarray(lat, dtype=np.float64)
    lon = np.asarray(lon, dtype=np.float64)
    x = np.floor((lon + 180.0) / 360.0 * n)
    y = np.floor((1.0 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2.0 * n)
    return np.clip(x, 0, n - 1).astype(np.int64), np.clip(y, 0, n - 1).astype(np.int64)


def tid(x, y):
    return (np.asarray(x, dtype=np.int64) << 16) | np.asarray(y, dtype=np.int64)


def tid_xy(t):
    return int(t) >> 16, int(t) & 0xFFFF


# ---------------------------------------------------------------- container

def pack(meta, arrays):
    """Tiny container: b'LBCL', u32 header length, JSON header, then each array 16-aligned."""
    entries, blobs, off = [], [], 0
    for name, a in arrays.items():
        a = np.ascontiguousarray(a)
        pad = (-off) % 16
        off += pad
        entries.append([name, a.dtype.str, list(a.shape), off])
        blobs.append((pad, a.tobytes()))
        off += a.nbytes
    head = json.dumps({"meta": meta, "arrays": entries}, separators=(",", ":")).encode()
    head += b" " * ((-(8 + len(head))) % 16)
    out = bytearray(b"LBCL" + struct.pack("<I", len(head)) + head)
    for pad, b in blobs:
        out += b"\0" * pad + b
    return bytes(out)


def unpack(buf):
    assert buf[:4] == b"LBCL"
    hl = struct.unpack_from("<I", buf, 4)[0]
    h = json.loads(buf[8:8 + hl])
    base = 8 + hl
    arrays = {}
    for name, dt, shape, off in h["arrays"]:
        dt = np.dtype(dt)
        cnt = int(np.prod(shape)) if shape else 1
        arrays[name] = np.frombuffer(buf, dtype=dt, count=cnt, offset=base + off).reshape(shape)
    return h["meta"], arrays


# ---------------------------------------------------------------- whole graph

class Whole:
    """The .graph read with numpy (no per-edge Python objects). Everything the cell builder and the baseline router need."""

    def __init__(self, path):
        g = Graph(str(path))
        self.path, self.meta = str(path), g.meta
        s = g.sec
        self.sec = s  # the raw sections, for subclasses (WW-6 reads LANES, CONDITIONALS, WEEK_MASKS)
        self.n, self.m = g.n, g.m
        self.latlon = np.frombuffer(s["NODES"][1], dtype="<i4").reshape(-1, 2)
        self.nflags = np.frombuffer(s["NODE_FLAGS"][1], dtype="<u2")
        self.first = np.frombuffer(s["FWD_FIRST_OUT"][1], dtype="<u4")
        self.e = np.frombuffer(s["EDGES"][1], dtype=EDGE_DT)
        self.attrs = np.frombuffer(s["EDGE_ATTRS"][1], dtype="<u4").reshape(-1, 8)
        self.labels = np.frombuffer(s["LABELS"][1], dtype="<u4").reshape(-1, 4)
        ls = s.get("LABEL_SIGNS")
        self.signs = np.frombuffer(ls[1], dtype="<u4").reshape(-1, 2) if ls and len(ls[1]) == 8 * len(self.labels) else \
            np.zeros((len(self.labels), 2), dtype="<u4")
        self.strings = s["STRINGS"][1]
        self.way = np.frombuffer(s["EDGE_WAY_IDS"][1], dtype="<u8")
        self.osm = np.frombuffer(s["NODE_OSM_IDS"][1], dtype="<u8")
        self.geom = np.frombuffer(s["GEOMETRY"][1], dtype="<i4").reshape(-1, 2)
        c = s.get("CURVATURE")
        self.curv = np.frombuffer(c[1], dtype="i1") if c and len(c[1]) else None
        gr = s.get("GRADIENT")
        self.grad = np.frombuffer(gr[1], dtype="i1") if gr and len(gr[1]) else None
        f = s.get("FEATURES")
        self.feat = np.frombuffer(f[1], dtype=FEATURE_DT) if f else np.zeros(0, dtype=FEATURE_DT)
        self.tr = np.frombuffer(s["TURN_RESTRICTIONS"][1], dtype=TR_DT)
        self.tr_edges = np.frombuffer(s["RESTRICTION_EDGES"][1], dtype="<u4")
        self.src = np.repeat(np.arange(self.n, dtype=np.uint32), np.diff(self.first.astype(np.int64)))
        steps = np.maximum(1, (self.e["len"].astype(np.int64) + 499) // 500)
        self.grad_steps = steps
        self.grad_start = np.cumsum(steps) - steps
        if self.grad is not None:
            assert steps.sum() == len(self.grad)
        self.lat = self.latlon[:, 0] / 1e7
        self.lon = self.latlon[:, 1] / 1e7
        self._kd = None

    def string(self, off):
        ln = struct.unpack_from("<H", self.strings, off)[0]
        return bytes(self.strings[off:off + 2 + ln])

    def kdtree(self):
        if self._kd is None:
            self._kd = cKDTree(np.column_stack([self.lat, self.lon * math.cos(math.radians(35.5))]))
        return self._kd

    def edge_key_report(self):
        """Is (way id, source OSM node, target OSM node) unique per directed edge? Returns (duplicates, ordinal array)."""
        w, a, b = self.way, self.osm[self.src], self.osm[self.e["t"]]
        order = np.lexsort((b, a, w))
        ws, as_, bs = w[order], a[order], b[order]
        same = np.zeros(len(order), dtype=bool)
        same[1:] = (ws[1:] == ws[:-1]) & (as_[1:] == as_[:-1]) & (bs[1:] == bs[:-1])
        ordinal = np.zeros(len(order), dtype=np.uint8)
        run = 0
        # rank inside each run of equal keys (runs are tiny, a Python loop over the duplicates only)
        idx = np.nonzero(same)[0]
        for i in idx:
            run = ordinal[i - 1] + 1 if same[i - 1] else 1
            ordinal[i] = min(run, 255)
        out = np.zeros(self.m, dtype=np.uint8)
        out[order] = ordinal
        return int(same.sum()), out


# ---------------------------------------------------------------- builder

def local_strings(whole, offs):
    """Copy the strings at `offs` (global offsets) into a fresh pool. Returns (pool bytes, sorted unique offsets, their new offsets)."""
    u = np.unique(offs[offs != 0]) if len(offs) else np.zeros(0, dtype=np.uint32)
    pool = bytearray(b"\0\0")
    new = np.zeros(len(u), dtype=np.uint32)
    for i, o in enumerate(u):
        new[i] = len(pool)
        pool += whole.string(int(o))
    return bytes(pool), u, new


def remap_str(values, u, new):
    out = np.zeros(values.shape, dtype=np.uint32)
    nz = values != 0
    if nz.any():
        out[nz] = new[np.searchsorted(u, values[nz])]
    return out


def ranges(starts, counts):
    """Concatenate arange(start, start + count) for each pair."""
    counts = np.asarray(counts, dtype=np.int64)
    total = int(counts.sum())
    first = np.cumsum(counts) - counts
    return np.repeat(np.asarray(starts, dtype=np.int64) - first, counts) + np.arange(total, dtype=np.int64)


def build_level(whole, edge_mask, zoom, outdir, ordinal, label):
    """Cut the edges selected by `edge_mask` into zoom-`zoom` cells and write one xz file per cell. Returns the index list.

    A cell holds the nodes inside its tile that a selected edge touches, and the selected edges that leave those nodes. An edge whose
    target is in another cell is a border edge: the border table names the target by its stable OSM node id and its cell.
    """
    outdir = Path(outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    e, n = whole.e, whole.n
    sel = np.nonzero(edge_mask)[0]
    src, tgt = whole.src[sel].astype(np.int64), e["t"][sel].astype(np.int64)
    touched = np.unique(np.concatenate([src, tgt]))
    nx, ny = tile_xy(whole.lat[touched], whole.lon[touched], zoom)
    ntile_t = tid(nx, ny)
    ntile = np.full(n, -1, dtype=np.int64)
    ntile[touched] = ntile_t
    etile = ntile[src]
    # order edges by (tile, edge id), nodes by (tile, node id)
    eo = np.argsort(etile, kind="stable")
    sel, src, tgt, etile = sel[eo], src[eo], tgt[eo], etile[eo]
    no = np.argsort(ntile_t, kind="stable")
    touched, ntile_t = touched[no], ntile_t[no]
    tiles = np.unique(ntile_t)
    nb = np.searchsorted(ntile_t, tiles), np.searchsorted(ntile_t, tiles, side="right")
    eb = np.searchsorted(etile, tiles), np.searchsorted(etile, tiles, side="right")
    loc = np.full(n, -1, dtype=np.int64)
    # features and turn restrictions: which cell they go to
    epos = np.full(whole.m, -1, dtype=np.int64)
    epos[sel] = np.arange(len(sel))
    f_pos = epos[whole.feat["edge"]] if len(whole.feat) else np.zeros(0, dtype=np.int64)
    f_tile = np.where(f_pos >= 0, etile[np.maximum(f_pos, 0)], -1) if len(f_pos) else f_pos
    tr_rows = np.zeros(0, dtype=np.int64)
    if len(whole.tr):
        first_edge = whole.tr_edges[whole.tr["first"]].astype(np.int64)
        cnt = whole.tr["count"].astype(np.int64)
        all_ids = whole.tr_edges[ranges(whole.tr["first"], cnt)].astype(np.int64)
        row_of = np.repeat(np.arange(len(whole.tr)), cnt)
        ok = np.bincount(row_of, weights=edge_mask[all_ids].astype(np.float64), minlength=len(whole.tr)) == cnt
        tr_rows = np.nonzero(ok)[0]
        tr_tile = ntile[whole.src[first_edge[tr_rows]]]
    index = []
    total_raw = total_xz = 0
    for ti, t in enumerate(tiles):
        na, nb_ = nb[0][ti], nb[1][ti]
        ea, eb_ = eb[0][ti], eb[1][ti]
        nodes = touched[na:nb_]
        loc[nodes] = np.arange(len(nodes))
        ei, s_, t_ = sel[ea:eb_], src[ea:eb_], tgt[ea:eb_]
        ed = e[ei]
        nn, ne = len(nodes), len(ei)
        first_out = np.zeros(nn + 1, dtype=np.uint32)
        if ne:
            first_out[1:] = np.cumsum(np.bincount(loc[s_], minlength=nn))
        tl = loc[t_]
        internal = tl >= 0
        e_tgt = np.where(internal, tl, NONE).astype(np.uint32)
        bidx = np.nonzero(~internal)[0]
        b_osm, b_cell = whole.osm[t_[bidx]], ntile[t_[bidx]].astype(np.uint32)
        # geometry, curvature (shared by the two directions of a piece, so deduplicated by first point)
        has = ed["gc"] > 0
        ug, uf = np.unique(ed["gf"][has], return_index=True)
        ucnt = ed["gc"][has][uf].astype(np.int64)
        lstart = np.cumsum(ucnt) - ucnt
        e_gf = np.full(ne, NONE, dtype=np.uint32)
        e_gf[has] = lstart[np.searchsorted(ug, ed["gf"][has])]
        gidx = ranges(ug, ucnt)
        geom = whole.geom[gidx]
        curv = whole.curv[gidx] if whole.curv is not None else np.zeros(0, dtype="i1")
        grad = np.zeros(0, dtype="i1")
        if whole.grad is not None:
            grad = whole.grad[ranges(whole.grad_start[ei], whole.grad_steps[ei])]
        # attributes, labels, strings
        ua, ainv = np.unique(ed["attr"], return_inverse=True)
        ul, linv = np.unique(ed["label"], return_inverse=True)
        lab, sig = whole.labels[ul], whole.signs[ul]
        fsel = np.nonzero(f_tile == t)[0] if len(f_tile) else np.zeros(0, dtype=np.int64)
        feat = whole.feat[fsel].copy()
        pool, su, snew = local_strings(whole, np.concatenate([lab.ravel(), sig.ravel(), feat["detail"]]))
        lab, sig = remap_str(lab, su, snew), remap_str(sig, su, snew)
        feat["detail"] = remap_str(feat["detail"], su, snew)
        feat["edge"] = (f_pos[fsel] - ea).astype(np.uint32)  # local edge index
        # turn restrictions that start in this cell: sequence of stable edge keys
        trm = np.zeros((0, 4), dtype="<u2")
        trk = np.zeros((0, 3), dtype="<u8")
        if len(tr_rows):
            mine = tr_rows[tr_tile == t]
            if len(mine):
                cnt = whole.tr["count"][mine].astype(np.int64)
                ids = whole.tr_edges[ranges(whole.tr["first"][mine], cnt)].astype(np.int64)
                trk = np.column_stack([whole.way[ids], whole.osm[whole.src[ids]], whole.osm[e["t"][ids]]]).astype("<u8")
                trm = np.column_stack([cnt, whole.tr["applies"][mine], whole.tr["exc"][mine], whole.tr["cond"][mine] != NONE]).astype("<u2")
        x, y = tid_xy(t)
        meta = {"level": label, "zoom": zoom, "x": x, "y": y, "nodes": nn, "edges": ne, "border_edges": len(bidx),
                "graph_built_at": whole.meta.get("built_at"), "format": "lowbridge-cell-prototype-1"}
        arrays = {
            "n_osm": whole.osm[nodes], "n_latlon": whole.latlon[nodes], "n_flags": whole.nflags[nodes],
            "first_out": first_out, "e_tgt": e_tgt, "e_w": ed["w"], "e_len": ed["len"], "e_flags": ed["flags"], "e_rc": ed["rc"],
            "e_sp": ed["sp"], "e_gf": e_gf, "e_gc": ed["gc"], "e_attr": ainv.astype(np.uint32), "e_label": linv.astype(np.uint32),
            "e_way": whole.way[ei], "e_kord": ordinal[ei],
            "b_edge": bidx.astype(np.uint32), "b_osm": b_osm, "b_cell": b_cell,
            "geom": geom, "curv": curv, "grad": grad, "attrs": whole.attrs[ua], "labels": lab, "signs": sig, "strings": np.frombuffer(pool, dtype="u1"),
            "feat": feat, "tr_meta": trm, "tr_keys": trk,
        }
        raw = pack(meta, arrays)
        xz = lzma.compress(raw, preset=6)
        (outdir / f"{x}_{y}.cell.xz").write_bytes(xz)
        index.append({"x": x, "y": y, "nodes": nn, "edges": ne, "border": len(bidx), "raw": len(raw), "xz": len(xz)})
        total_raw += len(raw)
        total_xz += len(xz)
        loc[nodes] = -1
    (outdir / "index.json").write_text(json.dumps({"level": label, "zoom": zoom, "cells": index, "raw": total_raw, "xz": total_xz}))
    return index


def build(whole, outdir, local_zoom=LOCAL_ZOOM, hw_zoom=HW_ZOOM, hw_classes=(2, 3, 4)):
    outdir = Path(outdir)
    dup, ordinal = whole.edge_key_report()
    print(f"edge keys (way, src osm, dst osm): {whole.m} edges, {dup} duplicates", flush=True)
    stats = {"edge_key_duplicates": dup, "edges": whole.m, "nodes": whole.n}
    t0 = time.time()
    idx = build_level(whole, np.ones(whole.m, dtype=bool), local_zoom, outdir / f"local-z{local_zoom}", ordinal, "local")
    print(f"local z{local_zoom}: {len(idx)} cells in {time.time() - t0:.0f}s", flush=True)
    for c in hw_classes:
        t0 = time.time()
        label = f"hw-{CLASSES[c]}"
        idx = build_level(whole, whole.e["rc"] <= c, hw_zoom, outdir / f"{label}-z{hw_zoom}", ordinal, label)
        print(f"{label} z{hw_zoom}: {len(idx)} cells in {time.time() - t0:.0f}s", flush=True)
    (outdir / "build.json").write_text(json.dumps({**stats, "local_zoom": local_zoom, "hw_zoom": hw_zoom, "hw_classes": list(hw_classes),
                                                   "graph_built_at": whole.meta.get("built_at"), "graph_version": whole.meta.get("version")}))


# ---------------------------------------------------------------- baseline router

class Baseline:
    """Whole-graph Dijkstra on weight_ms (parallel edges collapsed to the cheapest)."""

    def __init__(self, whole):
        self.w = whole
        s, t, wt = whole.src.astype(np.int64), whole.e["t"].astype(np.int64), whole.e["w"].astype(np.int64)
        order = np.lexsort((wt, t, s))
        s, t, wt = s[order], t[order], wt[order]
        keep = np.ones(len(s), dtype=bool)
        keep[1:] = (s[1:] != s[:-1]) | (t[1:] != t[:-1])
        self.eid = order[keep]
        s, t, wt = s[keep], t[keep], wt[keep]
        self.key = s * whole.n + t
        self.csr = csr_matrix((wt.astype(np.float64), (s, t)), shape=(whole.n, whole.n))

    def snap(self, lat, lon):
        d, i = self.w.kdtree().query([lat, lon * math.cos(math.radians(35.5))])
        return int(i)

    def route(self, a, b):
        limit = 600_000.0
        while True:
            dist, pred = dijkstra(self.csr, directed=True, indices=a, return_predecessors=True, limit=limit)
            if np.isfinite(dist[b]) or limit > 8e7:
                break
            limit *= 2
        if not np.isfinite(dist[b]):
            return None
        path = [b]
        while path[-1] != a:
            path.append(int(pred[path[-1]]))
        path.reverse()
        return float(dist[b]), path

    def path_edges(self, path):
        k = np.array(path[:-1], dtype=np.int64) * self.w.n + np.array(path[1:], dtype=np.int64)
        return self.eid[np.searchsorted(self.key, k)]


# ---------------------------------------------------------------- stitcher

class Cell:
    def __init__(self, raw, xz_bytes):
        meta, a = unpack(raw)
        self.meta, self.xz, self.raw = meta, xz_bytes, len(raw)
        self.osm, self.latlon, self.first = a["n_osm"], a["n_latlon"], a["first_out"]
        self.tgt, self.w, self.rc = a["e_tgt"], a["e_w"], a["e_rc"]
        self.b_edge, self.b_osm, self.b_cell = a["b_edge"], a["b_osm"], a["b_cell"]
        self.a = a  # the rest (geometry, labels, ...) is kept for the contract; routing does not read it


class CellStore:
    """Reads cell files. `fetch` returns the cell and counts its compressed bytes once per trip (the caller's `seen` set)."""

    def __init__(self, root, local_zoom, hw_zoom, hw_class_name):
        self.dirs = {"local": Path(root) / f"local-z{local_zoom}", "hw": Path(root) / f"hw-{hw_class_name}-z{hw_zoom}"}
        self.zoom = {"local": local_zoom, "hw": hw_zoom}
        self.have = {k: {(c["x"], c["y"]): c for c in json.loads((d / "index.json").read_text())["cells"]} for k, d in self.dirs.items()}
        self.cache = {}

    def exists(self, level, x, y):
        return (x, y) in self.have[level]

    def get(self, level, x, y):
        k = (level, x, y)
        if k not in self.cache:
            p = self.dirs[level] / f"{x}_{y}.cell.xz"
            xz = p.read_bytes()
            self.cache[k] = Cell(lzma.decompress(xz), len(xz))
        return self.cache[k]


def assemble(cells):
    """Join cells on OSM node ids. Returns dict(osm, latlon, csr, eid_info). Border edges whose target cell is not loaded are dropped."""
    osm_all = np.concatenate([c.osm for c in cells])
    ll_all = np.concatenate([c.latlon for c in cells])
    offs = np.cumsum([0] + [len(c.osm) for c in cells])
    uo, first_idx, inv = np.unique(osm_all, return_index=True, return_inverse=True)
    S, T, W = [], [], []
    for k, c in enumerate(cells):
        nn = len(c.osm)
        if not len(c.tgt):
            continue
        src_local = np.repeat(np.arange(nn), np.diff(c.first.astype(np.int64)))
        s = inv[offs[k] + src_local]
        t = np.full(len(c.tgt), -1, dtype=np.int64)
        internal = c.tgt != NONE
        t[internal] = inv[offs[k] + c.tgt[internal].astype(np.int64)]
        if len(c.b_edge):
            pos = np.searchsorted(uo, c.b_osm)
            pos = np.minimum(pos, len(uo) - 1)
            found = uo[pos] == c.b_osm
            t[c.b_edge[found].astype(np.int64)] = pos[found]
        ok = t >= 0
        S.append(s[ok])
        T.append(t[ok])
        W.append(c.w[ok].astype(np.int64))
    S, T, W = np.concatenate(S), np.concatenate(T), np.concatenate(W)
    K = len(uo)
    order = np.lexsort((W, T, S))
    S, T, W = S[order], T[order], W[order]
    keep = np.ones(len(S), dtype=bool)
    keep[1:] = (S[1:] != S[:-1]) | (T[1:] != T[:-1])
    S, T, W = S[keep], T[keep], W[keep]
    return {"osm": uo, "latlon": ll_all[first_idx], "csr": csr_matrix((W.astype(np.float64), (S, T)), shape=(K, K)),
            "S": S, "T": T}


def ring(cells, r, zmax):
    """Tiles within Chebyshev distance r of any tile in `cells`."""
    out = set()
    for x, y in cells:
        for dx in range(-r, r + 1):
            for dy in range(-r, r + 1):
                if 0 <= x + dx < zmax and 0 <= y + dy < zmax:
                    out.add((x + dx, y + dy))
    return out


class Stitcher:
    def __init__(self, store, endpoint_ring=1, corridor_ring=0, hw_margin=0.25, max_iter=6):
        self.st, self.er, self.cr, self.margin, self.max_iter = store, endpoint_ring, corridor_ring, hw_margin, max_iter

    def hw_tiles(self, o, d):
        z = self.st.zoom["hw"]
        lat0, lat1 = min(o[0], d[0]) - self.margin, max(o[0], d[0]) + self.margin
        lon0, lon1 = min(o[1], d[1]) - self.margin, max(o[1], d[1]) + self.margin
        x0, y1 = tile_xy(lat0, lon0, z)
        x1, y0 = tile_xy(lat1, lon1, z)
        return {(x, y) for x in range(int(x0), int(x1) + 1) for y in range(int(y0), int(y1) + 1) if self.st.exists("hw", x, y)}

    def route(self, o, d):
        """o, d = (lat, lon). Returns dict(cost_ms, osm path, loaded cells, fetched bytes) or None."""
        zl, zmax = self.st.zoom["local"], 2 ** self.st.zoom["local"]
        ox, oy = (int(v) for v in tile_xy(o[0], o[1], zl))
        dx_, dy_ = (int(v) for v in tile_xy(d[0], d[1], zl))
        hw = self.hw_tiles(o, d)
        local = {c for c in ring({(ox, oy), (dx_, dy_)}, self.er, zmax) if self.st.exists("local", *c)}
        endpoint_cells = set(local)
        res = None
        for it in range(self.max_iter + 8):
            cells = [self.st.get("local", *c) for c in sorted(local)] + [self.st.get("hw", *c) for c in sorted(hw)]
            g = assemble(cells)
            a = self.snap(g, o, endpoint_cells)
            b = self.snap(g, d, endpoint_cells)
            if a is None or b is None:
                return None
            dist, pred = dijkstra(g["csr"], directed=True, indices=a, return_predecessors=True)
            if not np.isfinite(dist[b]):
                # not connected inside what is loaded: widen the local cells by one ring and retry
                local = {c for c in ring(local, 1, zmax) if self.st.exists("local", *c)}
                continue
            path = [b]
            while path[-1] != a:
                path.append(int(pred[path[-1]]))
            path.reverse()
            ll = g["latlon"][path]
            px, py = tile_xy(ll[:, 0] / 1e7, ll[:, 1] / 1e7, zl)
            need = {(int(x), int(y)) for x, y in zip(px, py)}
            need = {c for c in ring(need, self.cr, zmax) if self.st.exists("local", *c)}
            res = (float(dist[b]), path, g)
            if need <= local:
                break
            local |= need
        else:
            return None
        cost, path, g = res
        loaded = [("local", *c) for c in sorted(local)] + [("hw", *c) for c in sorted(hw)]
        xz = sum(self.st.get(l, x, y).xz for l, x, y in loaded)
        raw = sum(self.st.get(l, x, y).raw for l, x, y in loaded)
        return {"cost_ms": cost, "osm": g["osm"][path], "local": local, "hw": hw, "iterations": it + 1, "xz": xz, "raw": raw,
                "n_local": len(local), "n_hw": len(hw)}

    @staticmethod
    def snap(g, p, _cells):
        ll = g["latlon"]
        k = math.cos(math.radians(35.5))
        d2 = (ll[:, 0] / 1e7 - p[0]) ** 2 + ((ll[:, 1] / 1e7 - p[1]) * k) ** 2
        return int(np.argmin(d2)) if len(d2) else None


# ---------------------------------------------------------------- evaluation

def classify(whole, base, ref_path, st, res, hw_cutoff, zl, zh):
    """Why does the stitched route differ from the whole-graph route? Returns a label."""
    if res is None:
        return "no route found from the loaded cells"
    ref_nodes = whole.osm[ref_path]
    if res["osm"].shape == ref_nodes.shape and np.array_equal(res["osm"], ref_nodes):
        return "same"
    ref_cost = base.last_ref_cost
    if abs(res["cost_ms"] - ref_cost) <= 0.5:
        return "equal-time tie (other path of the same cost)"
    if res["cost_ms"] < ref_cost - 0.5:
        return "BUG: stitched is faster than the whole graph"
    eids = base.path_edges(ref_path)
    src = whole.src[eids].astype(np.int64)
    lx, ly = tile_xy(whole.lat[src], whole.lon[src], zl)
    hx, hy = tile_xy(whole.lat[src], whole.lon[src], zh)
    rc = whole.e["rc"][eids]
    miss_local = miss_hw = 0
    for i in range(len(eids)):
        if rc[i] <= hw_cutoff and (int(hx[i]), int(hy[i])) in res["hw"]:
            continue
        if (int(lx[i]), int(ly[i])) in res["local"]:
            continue
        if rc[i] <= hw_cutoff:
            miss_hw += 1
        else:
            miss_local += 1
    if miss_local:
        return "route needs a local road in a cell that was not loaded"
    if miss_hw:
        return "route needs a highway-level road in a z6 tile that was not loaded"
    return "other (snapping or ordering)"


def trip_points(trips):
    return [(t["id"], t.get("stratum", ""), (t["origin"]["lat"], t["origin"]["lon"]), (t["destination"]["lat"], t["destination"]["lon"]))
            for t in trips]


def cmd_eval(a):
    t0 = time.time()
    whole = Whole(a.graph)
    base = Baseline(whole)
    print(f"loaded whole graph + csr in {time.time() - t0:.0f}s", flush=True)
    trips = trip_points(json.loads(Path(a.trips).read_text())["trips"])
    if a.limit:
        trips = trips[:a.limit]
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ref_file = out / "reference.json"
    if ref_file.exists():
        ref = {k: v for k, v in json.loads(ref_file.read_text()).items()}
    else:
        ref = {}
    for tid_, _s, o, d in trips:
        if tid_ in ref:
            continue
        ai, bi = base.snap(*o), base.snap(*d)
        r = base.route(ai, bi)
        ref[tid_] = None if r is None else {"cost_ms": r[0], "path": r[1], "a": ai, "b": bi}
        if len(ref) % 50 == 0:
            print(f"reference {len(ref)}/{len(trips)}", flush=True)
    ref_file.write_text(json.dumps(ref))
    build_info = json.loads((Path(a.cells) / "build.json").read_text())
    zl, zh = build_info["local_zoom"], build_info["hw_zoom"]
    results = []
    for cfg in a.config:
        hw_name, er, cr = cfg.split(",")
        hw_cutoff = CLASSES.index(hw_name)
        store = CellStore(a.cells, zl, zh, hw_name)
        stitcher = Stitcher(store, endpoint_ring=int(er), corridor_ring=int(cr))
        rows, counts = [], Counter()
        t0 = time.time()
        for tid_, stratum, o, d in trips:
            r = ref[tid_]
            if r is None:
                continue
            base.last_ref_cost = r["cost_ms"]
            res = stitcher.route(o, d)
            label = classify(whole, base, r["path"], store, res, hw_cutoff, zl, zh)
            counts[label] += 1
            rows.append({"id": tid_, "stratum": stratum, "label": label, "ref_ms": r["cost_ms"],
                         "stitched_ms": None if res is None else res["cost_ms"], "cells": None if res is None else res["n_local"],
                         "hw_tiles": None if res is None else res["n_hw"], "xz_mb": None if res is None else res["xz"] / 1e6,
                         "raw_mb": None if res is None else res["raw"] / 1e6})
            store.cache = {k: v for k, v in store.cache.items()} if len(store.cache) < 400 else {}
        n = len(rows)
        same = counts["same"]
        tie = counts["equal-time tie (other path of the same cost)"]
        xz = sorted(r["xz_mb"] for r in rows if r["xz_mb"] is not None)
        summary = {"config": cfg, "trips": n, "same_route": same, "tie": tie, "same_route_pct": 100 * same / n,
                   "same_time_pct": 100 * (same + tie) / n, "labels": dict(counts), "seconds": time.time() - t0,
                   "max_xz_mb": xz[-1] if xz else None, "median_xz_mb": xz[len(xz) // 2] if xz else None}
        by = {}
        for r in rows:
            s = by.setdefault(r["stratum"], [0, 0])
            s[0] += 1
            s[1] += r["label"] == "same"
        summary["by_stratum_same"] = {k: f"{v[1]}/{v[0]}" for k, v in by.items()}
        print(json.dumps(summary), flush=True)
        results.append(summary)
        (out / f"trips_{cfg.replace(',', '_')}.json").write_text(json.dumps(rows))
    (out / "summary.json").write_text(json.dumps(results, indent=1))


def cmd_named(a):
    """Cells and MB fetched for the three named trips."""
    whole = Whole(a.graph)
    base = Baseline(whole)
    build_info = json.loads((Path(a.cells) / "build.json").read_text())
    zl, zh = build_info["local_zoom"], build_info["hw_zoom"]
    named = {"cross-town (Duke Hospital to Southpoint)": ((36.0073, -78.9370), (35.9060, -78.9460)),
             "Durham to Charlotte": ((35.9940, -78.8986), (35.2271, -80.8431)),
             "Durham to Asheville": ((35.9940, -78.8986), (35.5951, -82.5515))}
    out = []
    for cfg in a.config:
        hw_name, er, cr = cfg.split(",")
        for name, (o, d) in named.items():
            store = CellStore(a.cells, zl, zh, hw_name)  # fresh: nothing cached, so the bytes are a cold fetch
            res = Stitcher(store, int(er), int(cr)).route(o, d)
            ai, bi = base.snap(*o), base.snap(*d)
            ref = base.route(ai, bi)
            same = bool(res is not None and ref is not None and np.array_equal(res["osm"], whole.osm[ref[1]]))
            out.append({"config": cfg, "trip": name, "same_as_whole": same, "ref_km": float(whole.e["len"][base.path_edges(ref[1])].sum() / 10000),
                        "ref_min": ref[0] / 60000, "stitched_min": res["cost_ms"] / 60000, "local_cells": res["n_local"], "hw_tiles": res["n_hw"],
                        "xz_mb": res["xz"] / 1e6, "raw_mb": res["raw"] / 1e6, "iterations": res["iterations"]})
            print(json.dumps(out[-1]), flush=True)
    Path(a.out).mkdir(parents=True, exist_ok=True)
    (Path(a.out) / "named.json").write_text(json.dumps(out, indent=1))


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("--graph", required=True)
    b.add_argument("--out", required=True)
    b.add_argument("--local-zoom", type=int, default=LOCAL_ZOOM)
    b.add_argument("--hw-zoom", type=int, default=HW_ZOOM)
    for name in ("eval", "named"):
        e = sub.add_parser(name)
        e.add_argument("--graph", required=True)
        e.add_argument("--cells", required=True)
        e.add_argument("--trips", default=str(ROOT / "tests/rq/trips500.json"))
        e.add_argument("--out", required=True)
        e.add_argument("--config", nargs="+", default=["primary,1,0"], help="hwclass,endpoint_ring,corridor_ring")
        e.add_argument("--limit", type=int, default=0)
    a = p.parse_args()
    if a.cmd == "build":
        build(Whole(a.graph), a.out, a.local_zoom, a.hw_zoom)
    elif a.cmd == "eval":
        cmd_eval(a)
    else:
        cmd_named(a)


if __name__ == "__main__":
    main()
