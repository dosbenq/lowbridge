"""WW-6: graph cell format v1 and the production cell builder.

Contract: docs/interfaces/graph_cells.md (v1). Result: results/ww/WW-6.md. The WW-5 spike (scripts/ww/graph_cells.py) is the
prototype this grew from; it stays as the reproducible record of that result.

  python scripts/ww/cells_v1.py build --graph data/lb082/north-carolina.graph --out data/ww6
  python scripts/ww/cells_v1.py eval  --graph data/lb082/north-carolina.graph --cells data/ww6 --out data/ww6/eval --config hw,1,1 hw,buf3
  python scripts/ww/cells_v1.py report --graph ... --cells data/ww6     (bytes per array before and after, dense cell and the totals)

What v1 adds to the WW-5 prototype: a version header (readers reject another major), delta-coded node and shape coordinates,
curvature and gradient in an optional second file, the 1-byte edge ordinal in every key (restriction keys too), LANES,
CONDITIONALS and WEEK_MASKS carried in every cell, a middle level at zoom 8, and an incremental builder that writes `cells.json`.
"""
import argparse
import hashlib
import json
import lzma
import math
import struct
import sys
import time
from collections import Counter
from pathlib import Path

import numpy as np
from scipy.sparse.csgraph import dijkstra

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import graph_cells as gc  # noqa: E402  (the WW-5 prototype: tiles, Whole, Baseline, assemble)

NONE = 0xFFFFFFFF
MAJOR, MINOR = 1, 0
MAGIC = b"LBCL"
XZ_PRESET = 6

# Levels: name -> (tile zoom, highest road_class number included, or None for every edge). A `hw` or `mid` tile holds only roads
# at or above the class cutoff; every edge of the graph is in a `local` cell as well.
LEVELS = {"local": (10, None), "mid": (8, 3), "hw": (6, 2)}

COND_DT = np.dtype([("key", "u1"), ("vc", "u1"), ("parse", "u1"), ("tz", "u1"), ("value", "<u4"), ("thr", "<u4"), ("wm", "<u4"),
                    ("raw", "<u4"), ("unit", "u1"), ("res", "u1", (3,))])
assert COND_DT.itemsize == 24

# Arrays kept out of the main cell file, in the optional shape file (`.shape.xz`): routing never reads them.
AUX_ARRAYS = ("curv", "grad")
# Arrays stored as zigzag-varint deltas along axis 0 (`dv`): coordinates and CSR offsets. Everything else is stored as it is.
DELTA_ARRAYS = ("n_latlon", "geom", "b_latlon", "first_out")


# ---------------------------------------------------------------- varint delta codec

def zz_encode(v):
    """Zigzag LEB128 varints of an int64 array (little end first, bit 7 = more bytes follow)."""
    v = np.asarray(v, dtype=np.int64).ravel()
    z = ((v << 1) ^ (v >> 63)).astype(np.uint64)
    nb = np.ones(len(z), dtype=np.int64)
    t = z >> np.uint64(7)
    while t.any():
        nb += t > 0
        t = t >> np.uint64(7)
    out = np.zeros(int(nb.sum()), dtype=np.uint8)
    start = np.cumsum(nb) - nb
    rest = z.copy()
    for i in range(10):
        m = nb > i
        if not m.any():
            break
        out[start[m] + i] = (rest[m] & np.uint64(0x7F)).astype(np.uint8) | ((nb[m] > i + 1).astype(np.uint8) << 7)
        rest[m] >>= np.uint64(7)
    return out.tobytes()


def zz_decode(buf, count):
    """Inverse of zz_encode for `count` values. Raises ValueError on a truncated or over-long stream."""
    b = np.frombuffer(buf, dtype=np.uint8)
    ends = np.nonzero(b < 0x80)[0]
    if len(ends) != count or (len(b) and b[-1] >= 0x80):
        raise ValueError("varint stream does not hold the declared number of values")
    if count == 0:
        return np.zeros(0, dtype=np.int64)
    idx = np.repeat(np.arange(count), np.diff(np.concatenate([[-1], ends])))
    pos = np.arange(len(b)) - np.repeat(np.concatenate([[0], ends[:-1] + 1]), np.diff(np.concatenate([[-1], ends])))
    if pos.max() > 9:
        raise ValueError("varint longer than 10 bytes")
    z = np.zeros(count, dtype=np.uint64)
    np.add.at(z, idx, (b & 0x7F).astype(np.uint64) << (pos.astype(np.uint64) * np.uint64(7)))
    return ((z >> np.uint64(1)).astype(np.int64)) ^ -((z & np.uint64(1)).astype(np.int64))


def delta_encode(a):
    a = np.asarray(a).astype(np.int64)
    return zz_encode(np.diff(a, prepend=0, axis=0))


def delta_decode(buf, dtype, shape):
    d = zz_decode(buf, int(np.prod(shape))).reshape(shape)
    return np.cumsum(d, axis=0).astype(dtype)


# ---------------------------------------------------------------- container

def pack(meta, arrays, major=MAJOR, minor=MINOR):
    """`LBCL`, u16 major, u16 minor, u32 header length, JSON header (meta + array table), then each array's bytes 16-aligned.

    Array table row: [name, dtype, shape, offset, encoding, stored bytes]. encoding "raw": little-endian array as is.
    encoding "dv": delta along axis 0, zigzag varints (DELTA_ARRAYS)."""
    entries, blobs, off = [], [], 0
    for name, a in arrays.items():
        a = np.ascontiguousarray(a)
        if name in DELTA_ARRAYS and a.size:
            enc, data = "dv", delta_encode(a)
        else:
            enc, data = "raw", a.tobytes()
        pad = (-off) % 16
        off += pad
        entries.append([name, a.dtype.str, list(a.shape), off, enc, len(data)])
        blobs.append((pad, data))
        off += len(data)
    head = json.dumps({"meta": meta, "arrays": entries}, separators=(",", ":")).encode()
    head += b" " * ((-(12 + len(head))) % 16)
    out = bytearray(MAGIC + struct.pack("<HHI", major, minor, len(head)) + head)
    for pad, data in blobs:
        out += b"\0" * pad + data
    return bytes(out)


class CellFormatError(ValueError):
    pass


def unpack(buf):
    """Returns (meta, arrays). A reader rejects another major version (CellFormatError); a higher minor is read as is."""
    if buf[:4] != MAGIC:
        raise CellFormatError("not a cell file")
    major, minor, hl = struct.unpack_from("<HHI", buf, 4)
    if major != MAJOR:
        raise CellFormatError(f"cell format major {major} is not supported (this reader reads {MAJOR})")
    h = json.loads(buf[12:12 + hl])
    base = 12 + hl
    arrays = {}
    for name, dt, shape, off, enc, nbytes in h["arrays"]:
        dt = np.dtype(dt)
        cnt = int(np.prod(shape)) if shape else 1
        if enc == "raw":
            arrays[name] = np.frombuffer(buf, dtype=dt, count=cnt, offset=base + off).reshape(shape)
        elif enc == "dv":
            arrays[name] = delta_decode(buf[base + off:base + off + nbytes], dt, shape)
        else:
            raise CellFormatError(f"unknown array encoding {enc}")
    return {**h["meta"], "major": major, "minor": minor}, arrays


# ---------------------------------------------------------------- whole graph with the rule tables

KEY_ID_MASK = (1 << 56) - 1


def node_keys(osm):
    """Unique node keys: the OSM id in bits 0..55 and, in bits 56..63, how many nodes before this one (in node order) have the same id."""
    osm = np.asarray(osm, dtype=np.uint64)
    order = np.argsort(osm, kind="stable")
    s = osm[order]
    new = np.ones(len(s), dtype=bool)
    new[1:] = s[1:] != s[:-1]
    start = np.maximum.accumulate(np.where(new, np.arange(len(s)), 0))
    rep = np.empty(len(s), dtype=np.uint64)
    rep[order] = (np.arange(len(s)) - start).astype(np.uint64)
    assert rep.max(initial=0) < 256 and (osm >> np.uint64(56)).max(initial=0) == 0
    return osm | (rep << np.uint64(56))


class Whole(gc.Whole):
    """gc.Whole plus the tables a v1 cell carries: LANES, CONDITIONALS, WEEK_MASKS."""

    def __init__(self, path):
        super().__init__(path)
        s = self.sec
        self.lanes = np.frombuffer(s["LANES"][1], dtype="<u2")
        self.conds = np.frombuffer(s["CONDITIONALS"][1], dtype=COND_DT)
        self.weeks = np.frombuffer(s["WEEK_MASKS"][1], dtype="u1").reshape(-1, 84)
        # Node keys. An OSM node id is not unique in the graph: the builder splits a barrier node into two dead ends (136 on NC), both with
        # the same OSM id. Joining on the id alone would merge the two sides and open the barrier, so the key carries a repeat count in
        # its top byte (0 for the first node with that id). Everything below (n_osm, border and restriction keys) uses the key.
        self.osm_id = self.osm
        self.osm = node_keys(self.osm)


# ---------------------------------------------------------------- builder

def tile_key(zoom, x, y, level):
    return f"{level}/{zoom}/{x}/{y}"


def sha256(b):
    return hashlib.sha256(b).hexdigest()


def build_level(whole, edge_mask, level, zoom, outdir, ordinal, previous, stats, own=None, timezones=None, shapes=True):
    """Cut the edges of `edge_mask` into zoom-`zoom` cells, write the changed ones, return the index rows.

    For a graph that is one piece of a larger one (WW-20): `own(x, y)` says which tiles this piece owns (the others are not written),
    `timezones(latlon_e7)` gives a cell's `meta.timezones` from its nodes' coordinates, and `shapes=False` leaves the shape files out.

    Same cut as the WW-5 prototype (a node belongs to the tile it lies in, an edge to the tile of its source, a border edge names its
    target by OSM id) plus the v1 tables. `previous` maps a cell key to its row in the last cells.json: a cell whose raw bytes hash the
    same is not written again (its row is carried over and marked unchanged)."""
    outdir = Path(outdir)
    e, n = whole.e, whole.n
    sel = np.nonzero(edge_mask)[0]
    src, tgt = whole.src[sel].astype(np.int64), e["t"][sel].astype(np.int64)
    touched = np.unique(np.concatenate([src, tgt]))
    nx, ny = gc.tile_xy(whole.lat[touched], whole.lon[touched], zoom)
    ntile_t = gc.tid(nx, ny)
    ntile = np.full(n, -1, dtype=np.int64)
    ntile[touched] = ntile_t
    etile = ntile[src]
    eo = np.argsort(etile, kind="stable")
    sel, src, tgt, etile = sel[eo], src[eo], tgt[eo], etile[eo]
    no = np.argsort(ntile_t, kind="stable")
    touched, ntile_t = touched[no], ntile_t[no]
    tiles = np.unique(ntile_t)
    nb = np.searchsorted(ntile_t, tiles), np.searchsorted(ntile_t, tiles, side="right")
    eb = np.searchsorted(etile, tiles), np.searchsorted(etile, tiles, side="right")
    loc = np.full(n, -1, dtype=np.int64)
    epos = np.full(whole.m, -1, dtype=np.int64)
    epos[sel] = np.arange(len(sel))
    f_pos = epos[whole.feat["edge"]] if len(whole.feat) else np.zeros(0, dtype=np.int64)
    f_tile = np.where(f_pos >= 0, etile[np.maximum(f_pos, 0)], -1) if len(f_pos) else f_pos
    # turn restrictions whose edges are all in this level go to the cell of their first edge
    tr_rows = np.zeros(0, dtype=np.int64)
    tr_tile = np.zeros(0, dtype=np.int64)
    if len(whole.tr):
        first_edge = whole.tr_edges[whole.tr["first"]].astype(np.int64)
        cnt = whole.tr["count"].astype(np.int64)
        all_ids = whole.tr_edges[gc.ranges(whole.tr["first"], cnt)].astype(np.int64)
        row_of = np.repeat(np.arange(len(whole.tr)), cnt)
        ok = np.bincount(row_of, weights=edge_mask[all_ids].astype(np.float64), minlength=len(whole.tr)) == cnt
        tr_rows = np.nonzero(ok)[0]
        tr_tile = ntile[whole.src[first_edge[tr_rows]]]
    index = []
    for ti, t in enumerate(tiles):
        if own is not None and not own(*gc.tid_xy(t)):
            continue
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
        b_osm, b_cell, b_latlon = whole.osm[t_[bidx]], ntile[t_[bidx]].astype(np.uint32), whole.latlon[t_[bidx]]
        # shape points (one run per road piece, shared by its two directions), curvature and gradient follow them
        has = ed["gc"] > 0
        ug, uf = np.unique(ed["gf"][has], return_index=True)
        ucnt = ed["gc"][has][uf].astype(np.int64)
        lstart = np.cumsum(ucnt) - ucnt
        e_gf = np.full(ne, NONE, dtype=np.uint32)
        e_gf[has] = lstart[np.searchsorted(ug, ed["gf"][has])]
        gidx = gc.ranges(ug, ucnt)
        geom = whole.geom[gidx]
        curv = whole.curv[gidx] if whole.curv is not None else np.zeros(0, dtype="i1")
        grad = np.zeros(0, dtype="i1")
        if whole.grad is not None:
            grad = whole.grad[gc.ranges(whole.grad_start[ei], whole.grad_steps[ei])]
        # restrictions that start here, and the conditional rows they point at
        trm = np.zeros((0, 4), dtype="<u4")
        trk = np.zeros((0, 4), dtype="<u8")
        trc = np.zeros(0, dtype="<u4")
        tr_cond_old = np.zeros(0, dtype=np.int64)
        if len(tr_rows):
            mine = tr_rows[tr_tile == t]
            if len(mine):
                cnt = whole.tr["count"][mine].astype(np.int64)
                ids = whole.tr_edges[gc.ranges(whole.tr["first"][mine], cnt)].astype(np.int64)
                trk = np.column_stack([whole.way[ids], whole.osm[whole.src[ids]], whole.osm[e["t"][ids]], ordinal[ids]]).astype("<u8")
                trc = ntile[whole.src[ids]].astype("<u4")  # the cell of each edge: a missing one makes the restriction unknown
                tr_cond_old = whole.tr["cond"][mine].astype(np.int64)
                trm = np.column_stack([cnt, whole.tr["applies"][mine], whole.tr["exc"][mine], tr_cond_old]).astype("<u4")
        # attribute rows, then the lane runs and conditional runs they point at (renumbered, so a cell reads alone)
        ua, ainv = np.unique(ed["attr"], return_inverse=True)
        attrs = whole.attrs[ua].copy()
        lane_n = (attrs[:, 3] >> 24).astype(np.int64)
        lane_has = (attrs[:, 4] != NONE) & (lane_n > 0)
        lanes = whole.lanes[gc.ranges(attrs[lane_has, 4], lane_n[lane_has])] if lane_has.any() else np.zeros(0, dtype="<u2")
        new_first = np.cumsum(lane_n[lane_has]) - lane_n[lane_has]
        attrs[:, 4] = NONE
        attrs[lane_has, 4] = new_first
        cond_n = (attrs[:, 6] & 0xFFFF).astype(np.int64)
        cond_has = (attrs[:, 5] != NONE) & (cond_n > 0)
        need = [gc.ranges(attrs[cond_has, 5], cond_n[cond_has])] if cond_has.any() else []
        trc_has = tr_cond_old != NONE
        if trc_has.any():
            need.append(tr_cond_old[trc_has])
        uc = np.unique(np.concatenate(need)) if need else np.zeros(0, dtype=np.int64)
        if cond_has.any():
            attrs[cond_has, 5] = np.searchsorted(uc, attrs[cond_has, 5])
        attrs[~cond_has, 5] = NONE
        if len(trm):
            trm[:, 3] = np.where(trc_has, np.searchsorted(uc, np.where(trc_has, tr_cond_old, 0)), NONE)
        conds = whole.conds[uc].copy()
        has_wm = conds["wm"] != NONE
        uw = np.unique(conds["wm"][has_wm]) if has_wm.any() else np.zeros(0, dtype=np.uint32)
        weeks = whole.weeks[uw] if len(uw) else np.zeros((0, 84), dtype="u1")
        conds["wm"][has_wm] = np.searchsorted(uw, conds["wm"][has_wm])
        # labels, strings
        ul, linv = np.unique(ed["label"], return_inverse=True)
        lab, sig = whole.labels[ul], whole.signs[ul]
        fsel = np.nonzero(f_tile == t)[0] if len(f_tile) else np.zeros(0, dtype=np.int64)
        feat = whole.feat[fsel].copy()
        pool, su, snew = gc.local_strings(whole, np.concatenate([lab.ravel(), sig.ravel(), feat["detail"], conds["raw"]]))
        lab, sig = gc.remap_str(lab, su, snew), gc.remap_str(sig, su, snew)
        feat["detail"] = gc.remap_str(feat["detail"], su, snew)
        feat["edge"] = (f_pos[fsel] - ea).astype(np.uint32)
        conds["raw"] = gc.remap_str(conds["raw"], su, snew)
        x, y = gc.tid_xy(t)
        meta = {"format": "lowbridge-cell", "level": level, "zoom": zoom, "x": x, "y": y, "nodes": nn, "edges": ne,
                "border_edges": len(bidx), "shape_points": len(geom), "graph_built_at": whole.meta.get("built_at"),
                "graph_version": whole.meta.get("version"), "country": whole.meta.get("country"),
                "timezones": whole.meta.get("timezones") if timezones is None else timezones(whole.latlon[nodes])}
        arrays = {
            "n_osm": whole.osm[nodes], "n_latlon": whole.latlon[nodes], "n_flags": whole.nflags[nodes],
            "first_out": first_out, "e_tgt": e_tgt, "e_w": ed["w"], "e_len": ed["len"], "e_flags": ed["flags"], "e_rc": ed["rc"],
            "e_sp": ed["sp"], "e_gf": e_gf, "e_gc": ed["gc"], "e_attr": ainv.astype(np.uint32), "e_label": linv.astype(np.uint32),
            "e_way": whole.way[ei], "e_kord": ordinal[ei],
            "b_edge": bidx.astype(np.uint32), "b_osm": b_osm, "b_cell": b_cell, "b_latlon": b_latlon,
            "geom": geom, "attrs": attrs, "lanes": lanes, "conds": np.ascontiguousarray(conds).view("u1").reshape(-1, 24),
            "weeks": weeks, "labels": lab, "signs": sig, "strings": np.frombuffer(pool, dtype="u1"),
            "feat": feat, "tr_meta": trm, "tr_keys": trk, "tr_cell": trc,
        }
        raw = pack(meta, arrays)
        key = tile_key(zoom, x, y, level)
        raw_sha = sha256(raw)
        prev = previous.get(key)
        row = {"key": key, "level": level, "zoom": zoom, "x": x, "y": y, "nodes": nn, "edges": ne, "border": len(bidx), "raw": len(raw),
               "raw_sha256": raw_sha}
        # the shape file (curvature and gradient), bound to the main file by its hash
        has_shape = shapes and (len(curv) or len(grad))
        shape_raw = pack({"format": "lowbridge-cell-shape", "level": level, "zoom": zoom, "x": x, "y": y, "cell_raw_sha256": raw_sha,
                          "edges": ne, "shape_points": len(geom)}, {"curv": curv, "grad": grad}) if has_shape else None
        for kind, data, ext in (("cell", raw, ".cell.xz"), ("shape", shape_raw, ".shape.xz")):
            if data is None:
                continue
            path = outdir / (key + ext)
            dh = sha256(data)
            pk = ("" if kind == "cell" else "shape_")
            if prev and prev.get(pk + "raw_sha256") == dh and path.exists():
                row.update({pk + "size": prev[pk + "size"], pk + "sha256": prev[pk + "sha256"], pk + "raw_sha256": dh})
                stats["unchanged"] += 1
                continue
            xz = lzma.compress(data, preset=XZ_PRESET)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(xz)
            row.update({pk + "size": len(xz), pk + "sha256": sha256(xz), pk + "raw_sha256": dh})
            if kind == "shape":
                row["shape_raw"] = len(data)
            stats["written"] += 1
        index.append(row)
        loc[nodes] = -1
    return index


def build(whole, outdir, levels=LEVELS):
    """Build every level into `outdir` and write `cells.json` (key, size, sha256 per file). Incremental: cells whose bytes did not
    change since the last `cells.json` there are left alone. Returns the index."""
    outdir = Path(outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    prev_file = outdir / "cells.json"
    previous = {}
    if prev_file.exists():
        old = json.loads(prev_file.read_text())
        if old.get("format_major") == MAJOR:
            previous = {c["key"]: c for c in old["cells"]}
    dup, ordinal = whole.edge_key_report()
    stats = {"written": 0, "unchanged": 0}
    cells = []
    for name, (zoom, cutoff) in levels.items():
        t0 = time.time()
        mask = np.ones(whole.m, dtype=bool) if cutoff is None else whole.e["rc"] <= cutoff
        rows = build_level(whole, mask, name, zoom, outdir, ordinal, previous, stats)
        cells += rows
        print(f"{name} z{zoom}: {len(rows)} cells in {time.time() - t0:.0f}s", flush=True)
    index = {"format": "lowbridge-cells", "format_major": MAJOR, "format_minor": MINOR,
             "graph": {"built_at": whole.meta.get("built_at"), "version": whole.meta.get("version"), "country": whole.meta.get("country"),
                       "nodes": whole.n, "edges": whole.m, "edge_key_duplicates": dup},
             "levels": {k: {"zoom": z, "max_road_class": c} for k, (z, c) in levels.items()}, "cells": cells}
    prev_file.write_text(json.dumps(index, separators=(",", ":")))
    print(f"edge keys: {dup} of {whole.m} repeat (way, source, target) and carry an ordinal; "
          f"cells written {stats['written']}, unchanged {stats['unchanged']}", flush=True)
    return index, stats


# ---------------------------------------------------------------- reader and stitcher

class Cell(gc.Cell):
    """A v1 main file read into the attributes the stitcher uses (the rest stays in `a`)."""

    def __init__(self, raw, xz_len, shape_xz=0):
        meta, a = unpack(raw)
        self.meta, self.xz, self.raw, self.shape_xz = meta, xz_len, len(raw), shape_xz
        self.osm, self.latlon, self.first = a["n_osm"], a["n_latlon"], a["first_out"]
        self.tgt, self.w, self.rc = a["e_tgt"], a["e_w"], a["e_rc"]
        self.b_edge, self.b_osm, self.b_cell = a["b_edge"], a["b_osm"], a["b_cell"]
        self.a = a

    def edge_keys(self):
        """(way, source OSM id, target OSM id, ordinal) of every edge of the cell, one row each, in edge order."""
        src = np.repeat(np.arange(len(self.osm)), np.diff(self.first.astype(np.int64)))
        tgt = np.where(self.tgt != NONE, self.osm[np.minimum(self.tgt, max(len(self.osm) - 1, 0))], 0).astype("<u8")
        tgt[self.b_edge] = self.b_osm
        return np.column_stack([self.a["e_way"], self.osm[src], tgt, self.a["e_kord"]]).astype("<u8")


class CellStore:
    """Reads a v1 cell tree (the output of `build`) from disk, counting compressed bytes the way a phone would fetch them."""

    def __init__(self, root):
        self.root = Path(root)
        idx = json.loads((self.root / "cells.json").read_text())
        if idx.get("format_major") != MAJOR:
            raise CellFormatError(f"cells.json major {idx.get('format_major')}")
        self.index = idx
        self.zoom = {k: v["zoom"] for k, v in idx["levels"].items()}
        self.rows = {(c["level"], c["x"], c["y"]): c for c in idx["cells"]}
        self.cache = {}

    def exists(self, level, x, y):
        return (level, x, y) in self.rows

    def get(self, level, x, y):
        k = (level, x, y)
        if k not in self.cache:
            r = self.rows[k]
            xz = (self.root / (r["key"] + ".cell.xz")).read_bytes()
            self.cache[k] = Cell(lzma.decompress(xz), len(xz), r.get("shape_size", 0))
        return self.cache[k]

    def shape(self, level, x, y):
        """The optional curvature and gradient arrays of a cell, checked against the main file's hash."""
        r = self.rows[(level, x, y)]
        if "shape_size" not in r:
            return None
        meta, a = unpack(lzma.decompress((self.root / (r["key"] + ".shape.xz")).read_bytes()))
        if meta["cell_raw_sha256"] != r["raw_sha256"]:
            raise CellFormatError("shape file does not belong to this cell")
        return a


def tiles_near(points, zoom, radius_km, exists):
    """Tiles of `zoom` under the square of half-side `radius_km` around any (lat, lon) point. The square's corners and edges are sampled every
    4 km or less, so a radius of more than half a tile still reaches the tiles in between."""
    pts = np.asarray(points, dtype=np.float64)
    steps = max(1, math.ceil(radius_km / 4))
    dlat = radius_km / 110.574
    dlon = radius_km / (111.320 * np.cos(np.radians(pts[:, 0])))
    out = set()
    for iy in range(2 * steps + 1):
        for ix in range(2 * steps + 1):
            sy, sx = (iy - steps) / steps, (ix - steps) / steps
            x, y = gc.tile_xy(pts[:, 0] + sy * dlat, pts[:, 1] + sx * dlon, zoom)
            out |= set(zip(x.tolist(), y.tolist()))
    return {c for c in out if exists(*c)}


def densify(ll, step_km=1.0):
    """Points along a polyline of (lat, lon) rows, at most `step_km` apart (long highway edges have no nodes in between)."""
    out = [ll[0]]
    for a, b in zip(ll[:-1], ll[1:]):
        d = math.hypot((b[0] - a[0]) * 110.574, (b[1] - a[1]) * 111.32 * math.cos(math.radians(a[0])))
        k = max(1, int(d / step_km))
        for i in range(1, k + 1):
            out.append((a[0] + (b[0] - a[0]) * i / k, a[1] + (b[1] - a[1]) * i / k))
    return np.array(out)


class Stitcher:
    """The corridor loop of WW-5 on v1 cells. `config`: how far to load around the ends and the route, and which highway level.

      end:  ("ring", r) rings of r cells around the start and end, or ("km", d) cells within d km of them
      route: ("ring", r) or ("km", d): cells the route passes through plus r rings, or cells within d km of the route
      hw: "hw" (zoom 6, primary and up), "mid" (zoom 8, secondary and up), or "auto": mid for trips shorter than `hw_switch_km`
    """

    def __init__(self, store, end=("ring", 1), route=("ring", 1), hw="hw", hw_switch_km=100.0, margin=0.25, max_iter=8):
        self.st, self.end, self.route_cfg, self.hw, self.switch, self.margin, self.max_iter = store, end, route, hw, hw_switch_km, margin, max_iter
        self.zl = store.zoom["local"]

    def hw_level(self, o, d):
        if self.hw != "auto":
            return self.hw
        km = math.hypot((o[0] - d[0]) * 110.574, (o[1] - d[1]) * 111.32 * math.cos(math.radians(o[0])))
        return "mid" if km < self.switch else "hw"

    def hw_tiles(self, level, o, d):
        z = self.st.zoom[level]
        lat0, lat1 = min(o[0], d[0]) - self.margin, max(o[0], d[0]) + self.margin
        lon0, lon1 = min(o[1], d[1]) - self.margin, max(o[1], d[1]) + self.margin
        x0, y1 = gc.tile_xy(lat0, lon0, z)
        x1, y0 = gc.tile_xy(lat1, lon1, z)
        return {(x, y) for x in range(int(x0), int(x1) + 1) for y in range(int(y0), int(y1) + 1) if self.st.exists(level, x, y)}

    def cells_for(self, cfg, points):
        kind, v = cfg
        if kind == "border":
            kind, v = "ring", 0  # the cells the route crosses; `route` adds the border neighbours
        ex = lambda x, y: self.st.exists("local", x, y)  # noqa: E731
        if kind == "km":
            return tiles_near(points, self.zl, v, ex)
        px, py = gc.tile_xy(np.asarray(points)[:, 0], np.asarray(points)[:, 1], self.zl)
        return {c for c in gc.ring(set(zip(px.tolist(), py.tolist())), v, 2 ** self.zl) if ex(*c)}

    def border_cells(self, local, pts, km):
        """Cells that a border edge of the loaded local cells leads to, for border edges whose source node is within `km` of `pts`."""
        from scipy.spatial import cKDTree  # noqa: PLC0415
        k = math.cos(math.radians(pts[0][0]))
        tree = cKDTree(np.column_stack([pts[:, 0] * 110.574, pts[:, 1] * 111.32 * k]))
        out = set()
        for c in local:
            cell = self.st.get("local", *c)
            if not len(cell.b_edge):
                continue
            node = np.searchsorted(cell.first, cell.b_edge, side="right") - 1
            ll = cell.latlon[node] / 1e7
            d, _ = tree.query(np.column_stack([ll[:, 0] * 110.574, ll[:, 1] * 111.32 * k]), distance_upper_bound=km)
            for t in np.unique(cell.b_cell[np.isfinite(d)]):
                x, y = gc.tid_xy(t)
                if self.st.exists("local", x, y):
                    out.add((x, y))
        return out

    def route(self, o, d):
        """o, d = (lat, lon). Returns a dict (cost, OSM path, cells loaded, bytes) or None."""
        lvl = self.hw_level(o, d)
        hw = self.hw_tiles(lvl, o, d)
        local = self.cells_for(self.end, np.array([o, d]))
        res, it = None, 0
        for it in range(self.max_iter + 8):
            cells = [self.st.get("local", *c) for c in sorted(local)] + [self.st.get(lvl, *c) for c in sorted(hw)]
            g = gc.assemble(cells)
            a, b = gc.Stitcher.snap(g, o, None), gc.Stitcher.snap(g, d, None)
            if a is None or b is None:
                return None
            dist, pred = dijkstra(g["csr"], directed=True, indices=a, return_predecessors=True)
            if not np.isfinite(dist[b]):
                # not connected inside what is loaded: widen the local cells by one ring and try again
                local = {c for c in gc.ring(local, 1, 2 ** self.zl) if self.st.exists("local", *c)}
                continue
            path = [b]
            while path[-1] != a:
                path.append(int(pred[path[-1]]))
            path.reverse()
            ll = g["latlon"][path] / 1e7
            pts = densify(ll)
            need = self.cells_for(self.route_cfg, pts)
            if self.route_cfg[0] == "border":
                need = self.cells_for(("ring", 0), pts) | self.border_cells(local, pts, self.route_cfg[1])
            res = (float(dist[b]), path, g)
            if need <= local:
                break
            local |= need
        else:
            return None
        cost, path, g = res
        loaded = [("local", *c) for c in sorted(local)] + [(lvl, *c) for c in sorted(hw)]
        xz = sum(self.st.get(*k).xz for k in loaded)
        raw = sum(self.st.get(*k).raw for k in loaded)
        return {"cost_ms": cost, "osm": g["osm"][path], "local": local, "hw": hw, "hw_level": lvl, "iterations": it + 1, "xz": xz, "raw": raw,
                "n_local": len(local), "n_hw": len(hw)}


def parse_config(s):
    """`hw,1,1` / `hw,buf3` / `auto,end4,buf3`: highway level, then the end policy and the route policy (n = rings, bufK / endK = km)."""
    p = s.split(",")
    hw, rest = p[0], p[1:]
    end, route = ("ring", 1), ("ring", 1)
    if len(rest) == 2 and rest[0].isdigit():  # the WW-5 spelling: endpoint ring, route ring
        end, route = ("ring", int(rest[0])), ("ring", int(rest[1]))
    else:
        for r in rest:
            if r.startswith("buf"):
                route = ("km", float(r[3:]))
            elif r.startswith("end"):
                end = ("km", float(r[3:]))
            elif r.startswith("ring"):
                route = ("ring", int(r[4:]))
            elif r.startswith("bord"):
                route = ("border", float(r[4:]))
    return hw, end, route


def classify(whole, base, ref_path, res, zl):
    """Why does the stitched route differ from the whole-graph route? A label."""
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
    lx, ly = gc.tile_xy(whole.lat[src], whole.lon[src], zl)
    missing = sum((int(lx[i]), int(ly[i])) not in res["local"] for i in range(len(eids)))
    return "route needs a local road in a cell that was not loaded" if missing else "other (snapping or ordering)"


def cmd_eval(a):
    t0 = time.time()
    whole = Whole(a.graph)
    base = gc.Baseline(whole)
    trips = gc.trip_points(json.loads(Path(a.trips).read_text())["trips"])
    if a.limit:
        trips = trips[:a.limit]
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ref_file = Path(a.reference) if a.reference else out / "reference.json"
    ref = json.loads(ref_file.read_text()) if ref_file.exists() else {}
    for tid_, _s, o, d in trips:
        if tid_ not in ref:
            ai, bi = base.snap(*o), base.snap(*d)
            r = base.route(ai, bi)
            ref[tid_] = None if r is None else {"cost_ms": r[0], "path": r[1], "a": ai, "b": bi}
    ref_file.write_text(json.dumps(ref))
    print(f"graph and reference ready in {time.time() - t0:.0f}s", flush=True)
    store = CellStore(a.cells)
    zl = store.zoom["local"]
    results = []
    for cfg in a.config:
        hw, end, route = parse_config(cfg)
        stitcher = Stitcher(store, end=end, route=route, hw=hw)
        rows, counts = [], Counter()
        t1 = time.time()
        for tid_, stratum, o, d in trips:
            r = ref[tid_]
            if r is None:
                continue
            base.last_ref_cost = r["cost_ms"]
            res = stitcher.route(o, d)
            label = classify(whole, base, r["path"], res, zl)
            counts[label] += 1
            rows.append({"id": tid_, "stratum": stratum, "label": label, "ref_ms": r["cost_ms"],
                         "stitched_ms": None if res is None else res["cost_ms"], "cells": None if res is None else res["n_local"],
                         "hw_tiles": None if res is None else res["n_hw"], "hw_level": None if res is None else res["hw_level"],
                         "xz_mb": None if res is None else res["xz"] / 1e6, "raw_mb": None if res is None else res["raw"] / 1e6})
            if len(store.cache) > 300:
                store.cache = {}
        n = len(rows)
        same, tie = counts["same"], counts["equal-time tie (other path of the same cost)"]
        xz = sorted(r["xz_mb"] for r in rows if r["xz_mb"] is not None)
        by = {}
        for r in rows:
            s = by.setdefault(r["stratum"], [0, 0, []])
            s[0] += 1
            s[1] += r["label"] == "same"
            if r["xz_mb"] is not None:
                s[2].append(r["xz_mb"])
        summary = {"config": cfg, "trips": n, "same_route": same, "tie": tie, "same_route_pct": 100 * same / n,
                   "same_time_pct": 100 * (same + tie) / n, "labels": dict(counts), "seconds": time.time() - t1,
                   "max_xz_mb": xz[-1] if xz else None, "p95_xz_mb": xz[int(len(xz) * 0.95)] if xz else None,
                   "median_xz_mb": xz[len(xz) // 2] if xz else None,
                   "by_stratum": {k: {"same": f"{v[1]}/{v[0]}", "median_mb": sorted(v[2])[len(v[2]) // 2] if v[2] else None,
                                      "max_mb": max(v[2]) if v[2] else None} for k, v in by.items()}}
        print(json.dumps(summary), flush=True)
        results.append(summary)
        (out / f"trips_{cfg.replace(',', '_')}.json").write_text(json.dumps(rows))
        (out / "summary.json").write_text(json.dumps(results, indent=1))


def cmd_named(a):
    """Cells and MB fetched for the three named trips (cold)."""
    whole = Whole(a.graph)
    base = gc.Baseline(whole)
    zl = json.loads((Path(a.cells) / "cells.json").read_text())["levels"]["local"]["zoom"]
    named = {"cross-town (Duke Hospital to Southpoint)": ((36.0073, -78.9370), (35.9060, -78.9460)),
             "Durham to Charlotte": ((35.9940, -78.8986), (35.2271, -80.8431)),
             "Durham to Asheville": ((35.9940, -78.8986), (35.5951, -82.5515))}
    out = []
    for cfg in a.config:
        hw, end, route = parse_config(cfg)
        for name, (o, d) in named.items():
            store = CellStore(a.cells)
            res = Stitcher(store, end=end, route=route, hw=hw).route(o, d)
            ref = base.route(base.snap(*o), base.snap(*d))
            same = bool(res is not None and np.array_equal(res["osm"], whole.osm[ref[1]]))
            out.append({"config": cfg, "trip": name, "same_as_whole": same, "ref_km": float(whole.e["len"][base.path_edges(ref[1])].sum() / 10000),
                        "ref_min": ref[0] / 60000, "stitched_min": res["cost_ms"] / 60000, "local_cells": res["n_local"],
                        "hw_tiles": res["n_hw"], "hw_level": res["hw_level"], "xz_mb": res["xz"] / 1e6, "raw_mb": res["raw"] / 1e6})
            print(json.dumps(out[-1]), flush=True)
    Path(a.out).mkdir(parents=True, exist_ok=True)
    (Path(a.out) / "named.json").write_text(json.dumps(out, indent=1))


def array_report(raw_v0_arrays, v1_arrays):
    """xz bytes per array: as the WW-5 prototype stored it (`before`, raw little-endian) and as v1 stores it (`after`)."""
    rows = {}
    for name, a in raw_v0_arrays.items():
        before = len(lzma.compress(np.ascontiguousarray(a).tobytes(), preset=XZ_PRESET))
        if name in AUX_ARRAYS:
            after = 0
        elif name in v1_arrays and name in DELTA_ARRAYS and v1_arrays[name].size:
            after = len(lzma.compress(delta_encode(v1_arrays[name]), preset=XZ_PRESET))
        elif name in v1_arrays:
            after = len(lzma.compress(np.ascontiguousarray(v1_arrays[name]).tobytes(), preset=XZ_PRESET))
        else:
            after = None
        rows[name] = (before, after)
    return rows


def cmd_report(a):
    """Bytes per array before (the WW-5 prototype's cell) and after (v1) on the densest local cell, and the totals of the whole tree."""
    store = CellStore(a.cells)
    rows = [r for r in store.index["cells"] if r["level"] == "local"]
    dense = max(rows, key=lambda r: r["edges"])
    old = gc.unpack(lzma.decompress((Path(a.ww5) / "local-z10" / f"{dense['x']}_{dense['y']}.cell.xz").read_bytes()))[1]
    cell = store.get("local", dense["x"], dense["y"])
    new = dict(cell.a)
    shape = store.shape("local", dense["x"], dense["y"]) or {}
    new.update(shape)
    rep = array_report(old, new)
    print(f"dense local cell {dense['x']}/{dense['y']}: {dense['nodes']} nodes, {dense['edges']} edges")
    print("array,before_xz_bytes,after_main_xz_bytes,note")
    tb = ta = 0
    for k in sorted(set(rep) | set(new)):
        b, af = rep.get(k, (None, None))
        note = "moved to the shape file" if k in AUX_ARRAYS else ("new in v1" if b is None else "")
        if k in ("b_latlon", "lanes", "conds", "weeks", "tr_cell"):
            note = "new in v1"
        if b is None:
            af = len(lzma.compress(np.ascontiguousarray(new[k]).tobytes(), preset=XZ_PRESET)) if k not in DELTA_ARRAYS else \
                len(lzma.compress(delta_encode(new[k]), preset=XZ_PRESET))
        print(f"{k},{b if b is not None else ''},{af if af is not None else ''},{note}")
        tb += b or 0
        ta += af or 0
    print(f"sum of arrays,{tb},{ta},")
    print(f"whole file,{dense_old_size(a, dense)},{store.rows[('local', dense['x'], dense['y'])]['size']} main + {store.rows[('local', dense['x'], dense['y'])].get('shape_size', 0)} shape,")
    for lvl in ("local", "mid", "hw"):
        rs = [r for r in store.index["cells"] if r["level"] == lvl]
        if not rs:
            continue
        sizes = sorted(r["size"] for r in rs)
        print(f"level {lvl}: {len(rs)} cells, main {sum(sizes) / 1e6:.1f} MB (median {sizes[len(sizes) // 2] / 1e6:.2f}, p95 {sizes[int(len(sizes) * .95)] / 1e6:.2f}, "
              f"largest {sizes[-1] / 1e6:.2f}), shape {sum(r.get('shape_size', 0) for r in rs) / 1e6:.1f} MB, raw main {sum(r['raw'] for r in rs) / 1e6:.1f} MB")


def dense_old_size(a, dense):
    return (Path(a.ww5) / "local-z10" / f"{dense['x']}_{dense['y']}.cell.xz").stat().st_size


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("--graph", required=True)
    b.add_argument("--out", required=True)
    r = sub.add_parser("report")
    r.add_argument("--cells", required=True)
    r.add_argument("--ww5", default="data/ww5")
    for name in ("eval", "named"):
        e = sub.add_parser(name)
        e.add_argument("--graph", required=True)
        e.add_argument("--cells", required=True)
        e.add_argument("--trips", default=str(ROOT / "tests/rq/trips500.json"))
        e.add_argument("--out", required=True)
        e.add_argument("--config", nargs="+", default=["hw,1,1"], help="hw|mid|auto,end,route: e.g. hw,1,1  hw,buf3  auto,end4,buf3")
        e.add_argument("--limit", type=int, default=0)
        e.add_argument("--reference", default="", help="reference.json from the whole graph (shared with WW-5 when the graph is the same)")
    a = p.parse_args()
    if a.cmd == "build":
        build(Whole(a.graph), a.out)
    elif a.cmd == "eval":
        cmd_eval(a)
    elif a.cmd == "report":
        cmd_report(a)
    else:
        cmd_named(a)


if __name__ == "__main__":
    main()
