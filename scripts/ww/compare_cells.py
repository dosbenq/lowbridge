"""WW-20: are two sets of cells the same road data? Compares every cell by content, whatever order its nodes and table rows are in.

  uv run python scripts/ww/compare_cells.py <cells dir A> <cells dir B> [--tiles 17/25,18/25]

Both folders hold v1 cells as `<level>/<z>/<x>/<y>.cell.xz`. A cell's nodes are numbered in the order of the graph it was cut from, so two
builds of the same roads do not give the same bytes. Each cell is reduced to sorted rows with every index resolved (nodes with coordinates
and flags; edges with their four-part key, weight, shape points, limits, lanes, conditional rules, names and signs; border targets;
features; turn restrictions) and the rows are compared. `--tiles`: only cells inside these zoom-6 tiles.

One difference is expected between two builds over different amounts of input: engine.build measures lengths on a running sum over all
ways, so a length, the weight computed from it or a feature's position along its edge can round the other way. A cell that differs only
by that (at most 1 dm, 2 ms or 2 units of 1/65535) is counted as "rounding", with the number of rows; anything else is "different".
"""
import argparse
import hashlib
import lzma
import struct
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cells_v1 import NONE, unpack  # noqa: E402

PARTS = ("nodes", "edges", "border", "features", "restrictions")


def canonical(raw):
    """One decoded cell -> {part: sha256 of its sorted rows}."""
    return {name: hashlib.sha256(repr(r).encode()).hexdigest() for name, r in rows(raw).items()}


def rounding_only(part, ra, rb):
    """The number of rows that differ, if the two sorted lists differ only by rounding; None otherwise."""
    if len(ra) != len(rb):
        return None
    n = 0
    for x, y in zip(ra, rb):
        if x == y:
            continue
        if part == "edges" and x[0] == y[0] and x[3:] == y[3:] and abs(x[1] - y[1]) <= 2 and abs(x[2] - y[2]) <= 1:
            n += 1
        elif part == "features" and (x[0],) + x[2:] == (y[0],) + y[2:] and abs(x[1] - y[1]) <= 2:
            n += 1
        else:
            return None
    return n


def rows(raw):
    """One decoded cell -> {part: its sorted rows, every index resolved}."""
    _, a = unpack(raw)
    pool = a["strings"].tobytes()

    def s(off):
        n = struct.unpack_from("<H", pool, int(off))[0]
        return pool[int(off) + 2:int(off) + 2 + n]

    conds, weeks, lanes = a["conds"], a["weeks"], a["lanes"]

    def cond(i):
        r = bytes(conds[i])
        wm, raw_ = struct.unpack_from("<II", r, 12)
        return (r[:3], r[4:12], b"" if wm == NONE else weeks[wm].tobytes(), s(raw_), r[20:])

    attr_rows = []
    for row in a["attrs"]:
        row = [int(v) for v in row]
        nl = row[3] >> 24
        ln = lanes[row[4]:row[4] + nl].tobytes() if row[4] != NONE and nl else b""
        cs = tuple(cond(row[5] + k) for k in range(row[6] & 0xFFFF)) if row[5] != NONE else ()
        attr_rows.append((tuple(row[:4]), ln, cs, row[6] >> 16, row[7]))
    label_rows = [tuple(s(v) for v in lab) + tuple(s(v) for v in sig) for lab, sig in zip(a["labels"], a["signs"])]
    osm = a["n_osm"]
    nodes = sorted(zip(osm.tolist(), a["n_latlon"][:, 0].tolist(), a["n_latlon"][:, 1].tolist(), a["n_flags"].tolist()))
    src = np.repeat(np.arange(len(osm)), np.diff(a["first_out"].astype(np.int64)))
    tgt = osm[np.minimum(a["e_tgt"], max(len(osm) - 1, 0))].copy() if len(osm) else np.zeros(0, np.uint64)
    tgt[a["b_edge"]] = a["b_osm"]
    keys = list(zip(a["e_way"].tolist(), osm[src].tolist(), tgt.tolist(), a["e_kord"].tolist()))
    geom = a["geom"]
    edges = []
    for j, k in enumerate(keys):
        gf, gc = int(a["e_gf"][j]), int(a["e_gc"][j])
        edges.append((k, int(a["e_w"][j]), int(a["e_len"][j]), int(a["e_flags"][j]), int(a["e_rc"][j]), int(a["e_sp"][j]),
                      geom[gf:gf + gc].tobytes() if gc else b"", attr_rows[a["e_attr"][j]], label_rows[a["e_label"][j]]))
    edges.sort()
    border = sorted((keys[e], int(c), int(la), int(lo)) for e, c, (la, lo) in zip(a["b_edge"], a["b_cell"], a["b_latlon"]))
    feats = []
    fb = a["feat"].tobytes()
    for i in range(len(fb) // 12):
        e, detail, frac, typ, d = struct.unpack_from("<IIHBB", fb, 12 * i)
        feats.append((keys[e], frac, typ, d, s(detail)))
    feats.sort()
    trs, pos = [], 0
    for cnt, ap, exc, c in a["tr_meta"].tolist():
        trs.append((tuple(map(tuple, a["tr_keys"][pos:pos + cnt].tolist())), ap, exc, cond(c) if c != NONE else (), tuple(a["tr_cell"][pos:pos + cnt].tolist())))
        pos += cnt
    trs.sort(key=repr)
    return dict(zip(PARTS, (nodes, edges, border, feats, trs)))


def cells_in(root, tiles=None):
    out = {}
    for f in Path(root).glob("*/*/*/*.cell.xz"):
        level, z, x = f.parts[-4], int(f.parts[-3]), int(f.parts[-2])
        y = int(f.name.split(".")[0])
        if tiles is None or (x >> (z - 6), y >> (z - 6)) in tiles:
            out[f"{level}/{z}/{x}/{y}"] = f
    return out


def compare(a_dir, b_dir, tiles=None):
    """-> {"cells": n compared, "same": n, "only_a": [...], "only_b": [...], "different": {key: [parts]}}"""
    A, B = cells_in(a_dir, tiles), cells_in(b_dir, tiles)
    res = {"cells": 0, "same": 0, "rounding": {}, "only_a": sorted(set(A) - set(B)), "only_b": sorted(set(B) - set(A)), "different": {}}
    for k in sorted(set(A) & set(B)):
        a_raw, b_raw = lzma.decompress(A[k].read_bytes()), lzma.decompress(B[k].read_bytes())
        ca, cb = canonical(a_raw), canonical(b_raw)
        bad = [p for p in PARTS if ca[p] != cb[p]]
        res["cells"] += 1
        if not bad:
            res["same"] += 1
            continue
        ra, rb = rows(a_raw), rows(b_raw)
        small = {p: rounding_only(p, ra[p], rb[p]) for p in bad}
        if all(v is not None for v in small.values()):
            res["rounding"][k] = small
        else:
            res["different"][k] = [p for p, v in small.items() if v is None]
    return res


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("a"); p.add_argument("b"); p.add_argument("--tiles")
    args = p.parse_args()
    t = {tuple(int(v) for v in s.split("/")) for s in args.tiles.split(",")} if args.tiles else None
    r = compare(args.a, args.b, t)
    print(f"{r['cells']} cells compared: {r['same']} the same, {len(r['rounding'])} the same except rounding, {len(r['different'])} different; only in A: {len(r['only_a'])}; only in B: {len(r['only_b'])}")
    for k, parts in r["rounding"].items():
        print(f"  {k}: rounding, {parts}")
    for k, parts in list(r["different"].items())[:20]:
        print(f"  {k}: {', '.join(parts)}")
    for name in ("only_a", "only_b"):
        for k in r[name][:10]:
            print(f"  {name}: {k}")
    sys.exit(1 if r["different"] or r["only_a"] or r["only_b"] else 0)
