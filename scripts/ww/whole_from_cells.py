#!/usr/bin/env python3
"""One whole `.graph` (docs/interfaces/graph.md v1.4) from the `local` cells of a set: the reference for long trips (results/nav/NAV-1.md).

  uv run python scripts/ww/whole_from_cells.py <cells dir> <out.graph> [--bbox lon0,lat0,lon1,lat1]

Every road of every local cell is in it, so a route on it is the best route the data has, with no corridor rule involved. This is a
joiner of its own (numpy, file-backed), not the engine's `CellJoin`. `engine.build` cannot make this file: it needs about 0.57 GB of memory per
million edges, and the US has 87 million. The lower 48 states come to about 7 GB of file and 3 GB of memory.

`--bbox` keeps the cells whose tile centre is inside (default: the lower 48).
"""
import argparse
import json
import lzma
import struct
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cells_v1 as C  # noqa: E402

NONE = 0xFFFFFFFF
REC = {1: 8, 2: 2, 3: 4, 4: 32, 5: 4, 6: 8, 7: 32, 8: 16, 9: 2, 10: 8, 11: 24, 12: 84, 13: 12, 14: 4, 15: 0, 16: 8, 17: 8, 18: 0, 19: 8, 20: 12}
EDGE = np.dtype([("tgt", "<u4"), ("w", "<u4"), ("len", "<u4"), ("gf", "<u4"), ("attr", "<u4"), ("label", "<u4"), ("gc", "<u2"), ("flags", "<u2"),
                 ("rc", "u1"), ("sp", "u1"), ("pad", "<u2")])


def shapes(buf):
    hl = struct.unpack_from("<I", buf, 8)[0]
    h = json.loads(buf[12:12 + hl])
    return h["meta"], {r[0]: r[2][0] for r in h["arrays"]}


def load(root, r):
    return lzma.decompress((root / (r["key"] + ".cell.xz")).read_bytes())


def centre(r):
    n = 1 << r["zoom"]
    return (r["x"] + .5) / n * 360 - 180, np.degrees(np.arctan(np.sinh(np.pi * (1 - 2 * (r["y"] + .5) / n))))


def build(root, out, bbox):
    t0 = time.time()

    def log(*a):
        print(f"{time.time() - t0:6.0f} s", *a, flush=True)
    idx = json.loads((root / "cells.json").read_text())
    rows = [r for r in idx["cells"] if r["level"] == "local"]
    if bbox:
        rows = [r for r in rows if bbox[0] <= centre(r)[0] <= bbox[2] and bbox[1] <= centre(r)[1] <= bbox[3]]
    rows.sort(key=lambda r: (r["x"], r["y"]))

    # 1. sizes and node keys
    names = ["n_osm", "e_tgt", "attrs", "lanes", "geom", "conds", "weeks", "labels", "strings", "feat", "tr_meta", "tr_cell"]
    cnt = {k: np.zeros(len(rows) + 1, np.int64) for k in names}
    zones, zmap, keys, country, built = [], [], [], "US", ""
    for i, r in enumerate(rows):
        buf = load(root, r)
        meta, s = shapes(buf)
        for k in names:
            cnt[k][i + 1] = s[k]
        for z in meta["timezones"]:
            if z not in zones:
                zones.append(z)
        zmap.append(np.array([zones.index(z) for z in meta["timezones"]], np.uint8))
        country, built = meta.get("country", country), meta.get("graph_built_at", built)
        keys.append(C.unpack(buf)[1]["n_osm"].astype(np.uint64))
        if i % 1000 == 0:
            log("sizes", i, "of", len(rows))
    base = {k: np.cumsum(v) for k, v in cnt.items()}
    n, m = int(base["n_osm"][-1]), int(base["e_tgt"][-1])
    keys = np.concatenate(keys)
    order = np.argsort(keys, kind="stable").astype(np.uint32)
    skeys = keys[order]
    assert (skeys[1:] != skeys[:-1]).all(), "a node key is in two cells"
    log(f"{len(rows)} cells, {n} nodes, {m} edges, zones {zones}")

    def node(k):  # global id of node keys, -1 when the node is in no cell of the build
        p = np.minimum(np.searchsorted(skeys, k), n - 1)
        return np.where(skeys[p] == k, order[p].astype(np.int64), -1)

    meta = json.dumps({"region": "whole-from-cells", "built_at": built, "osm_timestamp": "", "country": country, "timezones": zones}).encode()
    size = {1: n, 2: n, 3: n + 1, 4: m, 5: n + 1, 6: m, 7: base["attrs"][-1], 8: base["labels"][-1], 9: base["lanes"][-1], 10: base["geom"][-1],
            11: base["conds"][-1], 12: base["weeks"][-1], 13: base["tr_meta"][-1], 14: base["tr_cell"][-1], 15: base["strings"][-1] + 2, 16: m, 17: n,
            18: len(meta), 19: base["labels"][-1], 20: base["feat"][-1]}
    off, at = {}, 32 + 32 * len(size)
    for i in size:
        at = (at + 15) & ~15
        off[i] = at
        at += int(size[i]) * (REC[i] or 1)
    total = (at + 15) & ~15
    log(f"file {total / 1e9:.2f} GB")
    with open(out, "wb") as f:
        f.truncate(total)
    f = np.memmap(out, np.uint8, "r+")

    def sec(i, dt, cols=None):
        a = f[off[i]:off[i] + int(size[i]) * (REC[i] or 1)].view(dt)
        return a.reshape(-1, cols) if cols else a
    head = struct.pack("<IHHIIIIQ", 0x5247424C, 1, 4, len(size), n, m, 0, total)
    for i in size:
        head += struct.pack("<IIQQII", i, REC[i], off[i], int(size[i]) * (REC[i] or 1), 0, 0)
    f[:len(head)] = np.frombuffer(head, np.uint8)
    f[off[18]:off[18] + len(meta)] = np.frombuffer(meta, np.uint8)

    # 2. nodes, edges, tables
    first = np.zeros(n + 1, np.uint32)
    kord = np.zeros(m, np.uint8)
    S = {1: sec(1, "<i4", 2), 2: sec(2, "<u2"), 4: sec(4, EDGE), 7: sec(7, "<u4", 8), 8: sec(8, "<u4", 4), 9: sec(9, "<u2"), 10: sec(10, "<i4", 2),
         11: sec(11, "u1", 24), 12: sec(12, "u1", 84), 15: sec(15, "u1"), 16: sec(16, "<u8"), 17: sec(17, "<u8"), 19: sec(19, "<u4", 2), 20: sec(20, "u1", 12)}
    S[17][:] = keys & np.uint64((1 << 56) - 1)
    border_run, dropped, shared = {}, [], 0
    tr = []
    for i, r in enumerate(rows):
        a = C.unpack(load(root, r))[1]
        b = {k: int(v[i]) for k, v in base.items()}
        nn, ne = len(a["n_osm"]), len(a["e_tgt"])
        nb, eb = b["n_osm"], b["e_tgt"]

        def rs(x):  # string offsets: the cell's pool goes in without its own empty string
            return np.where(x == 0, 0, x.astype(np.int64) + b["strings"]).astype(np.uint32)
        S[15][b["strings"] + 2:b["strings"] + len(a["strings"])] = a["strings"][2:]
        S[1][nb:nb + nn] = a["n_latlon"]
        S[2][nb:nb + nn] = a["n_flags"]
        first[nb:nb + nn] = a["first_out"][:-1].astype(np.int64) + eb
        tgt = a["e_tgt"].astype(np.int64) + nb
        be = a["b_edge"].astype(np.int64)
        to = node(a["b_osm"].astype(np.uint64))
        tgt[be] = to
        E = np.zeros(ne, EDGE)
        gf = np.where((a["e_gf"] == NONE) | (a["e_gc"] == 0), NONE, a["e_gf"].astype(np.int64) + b["geom"])
        # both directions of a road piece share one run; when they are in two cells, the second one is pointed at the first one's
        src_of = np.searchsorted(a["first_out"].astype(np.int64), be, side="right") - 1
        for e, s, t in zip(be.tolist(), src_of.tolist(), a["b_osm"].tolist()):
            if gf[e] == NONE:
                continue
            u, c = int(a["n_osm"][s]), int(a["e_gc"][e])
            k = (min(u, t), max(u, t), int(a["e_way"][e]), a["geom"][int(a["e_gf"][e]):int(a["e_gf"][e]) + c].tobytes())
            if k in border_run:
                gf[e] = border_run[k]
                shared += 1
            else:
                border_run[k] = int(gf[e])
        if (to < 0).any():
            dropped += (be[to < 0] + eb).tolist()
            tgt[be[to < 0]] = nb  # replaced below
        E["tgt"], E["w"], E["len"], E["gf"], E["gc"] = tgt, a["e_w"], a["e_len"], gf, a["e_gc"]
        E["attr"], E["label"] = a["e_attr"] + np.uint32(b["attrs"]), a["e_label"] + np.uint32(b["labels"])
        E["flags"], E["rc"], E["sp"] = a["e_flags"], a["e_rc"], a["e_sp"]
        S[4][eb:eb + ne] = E
        S[16][eb:eb + ne] = a["e_way"]
        kord[eb:eb + ne] = a["e_kord"]
        at_ = a["attrs"].astype(np.int64).copy()
        empty = (at_ == 0).all(1)
        for col, k in ((4, "lanes"), (5, "conds")):
            use = (at_[:, col] != NONE) & ~empty
            at_[use, col] += b[k]
        S[7][b["attrs"]:b["attrs"] + len(at_)] = at_.astype(np.uint32)
        S[8][b["labels"]:b["labels"] + len(a["labels"])] = rs(a["labels"])
        S[19][b["labels"]:b["labels"] + len(a["signs"])] = rs(a["signs"])
        S[9][b["lanes"]:b["lanes"] + len(a["lanes"])] = a["lanes"]
        S[10][b["geom"]:b["geom"] + len(a["geom"])] = a["geom"]
        S[12][b["weeks"]:b["weeks"] + len(a["weeks"])] = a["weeks"]
        if len(a["conds"]):
            c = a["conds"].copy()
            c[:, 3] = zmap[i][c[:, 3]]
            v = c[:, 12:20].copy().view("<u4").reshape(-1, 2)
            w = v[:, 0].astype(np.int64)
            v[:, 0] = np.where(w == NONE, NONE, w + b["weeks"]).astype(np.uint32)
            v[:, 1] = rs(v[:, 1])
            c[:, 12:20] = v.view(np.uint8).reshape(-1, 8)
            S[11][b["conds"]:b["conds"] + len(c)] = c
        if len(a["feat"]):
            ft = np.frombuffer(a["feat"].tobytes(), np.uint8).reshape(-1, 12).copy()
            v = ft[:, :8].copy().view("<u4").reshape(-1, 2)
            v[:, 0] += np.uint32(eb)
            v[:, 1] = rs(v[:, 1])
            ft[:, :8] = v.view(np.uint8).reshape(-1, 8)
            S[20][b["feat"]:b["feat"] + len(ft)] = ft
        if len(a["tr_meta"]):
            tm = a["tr_meta"].astype(np.int64).copy()
            use = tm[:, 3] != NONE
            tm[use, 3] += b["conds"]
            tr.append((tm, a["tr_keys"].copy()))
        if i % 500 == 0:
            log("cells", i, "of", len(rows))
    first[n] = m
    S3 = sec(3, "<u4")
    S3[:] = first
    log("border runs shared", shared, "edges to a node outside the build", len(dropped))
    src = np.repeat(np.arange(n, dtype=np.uint32), np.diff(first.astype(np.int64)))
    # an edge that leaves the build becomes a loop at its own source that no route can use: the CSR stays as it is
    d = np.array(dropped, np.int64)
    if len(d):
        S[4]["tgt"][d] = src[d]
        S[4]["w"][d] = 0x3FFFFFFF
    tgt = np.array(S[4]["tgt"])

    # 3. reverse CSR
    ro = np.argsort(tgt, kind="stable").astype(np.uint32)
    rf = np.zeros(n + 1, np.int64)
    np.add.at(rf, 0, 0)
    rf[1:] = np.cumsum(np.bincount(tgt, minlength=n))
    sec(5, "<u4")[:] = rf
    R = sec(6, "<u4", 2)
    R[:, 0] = src[ro]
    R[:, 1] = ro
    del ro, rf, src
    log("reverse edges written")

    # 4. turn restrictions, by edge key
    tm = np.concatenate([t[0] for t in tr])
    tk = np.concatenate([t[1] for t in tr])
    s, t = node(tk[:, 1].astype(np.uint64)), node(tk[:, 2].astype(np.uint64))
    eid = np.full(len(tk), -1, np.int64)
    way = S[16]
    ok = (s >= 0) & (t >= 0)
    lo, hi = first[np.maximum(s, 0)].astype(np.int64), first[np.maximum(s, 0) + 1].astype(np.int64)
    for k in range(int((hi - lo).max())):
        q = np.flatnonzero(ok & (eid < 0) & (lo + k < hi))
        e = lo[q] + k
        hit = (way[e] == tk[q, 0]) & (tgt[e] == t[q]) & (kord[e] == (tk[q, 3] & np.uint64(255)).astype(np.uint8))
        eid[q[hit]] = e[hit]
    ends = np.cumsum(tm[:, 0])
    starts = ends - tm[:, 0]
    good = np.add.reduceat((eid < 0).astype(np.int64), starts) == 0
    log(f"restrictions {len(tm)}, with an edge outside the build {int((~good).sum())}")
    keep = np.repeat(good, tm[:, 0])
    e2, t2 = eid[keep], tm[good]
    o = np.argsort(e2[np.cumsum(t2[:, 0]) - t2[:, 0]], kind="stable")
    T, TE = sec(13, "u1", 12), sec(14, "<u4")
    # the file was laid out for every restriction; the ones left out are written as copies of the first (a repeated ban changes nothing)
    st = np.cumsum(t2[:, 0]) - t2[:, 0]
    TE[:len(e2)] = e2
    rec = np.zeros(len(T), np.dtype([("first", "<u4"), ("count", "u1"), ("applies", "u1"), ("exc", "<u2"), ("cond", "<u4")]))
    k = len(o)
    rec["first"][:k], rec["count"][:k], rec["applies"][:k], rec["exc"][:k], rec["cond"][:k] = st[o], t2[o, 0], t2[o, 1], t2[o, 2], t2[o, 3]
    rec[k:] = rec[0] if k else 0
    T[:] = rec.view(np.uint8).reshape(-1, 12)
    f.flush()
    log("done")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("cells", type=Path)
    p.add_argument("out")
    p.add_argument("--bbox", default="-125.5,24,-66,49.8")
    a = p.parse_args()
    build(a.cells, a.out, [float(x) for x in a.bbox.split(",")] if a.bbox else None)
