"""LB-011: agreement check between the Swift engine and the LB-003 Python reference on a
graph.md v1 file. Reuses `query` from scripts/stage0/lb-003/bidij.py unchanged (node-based
bidirectional Dijkstra, no turn restrictions); only the loader is new.

Usage (repo root):
  uv run python -I scripts/m1/lb-011/agree.py pairs   <graph> <pairs.csv> [count=200] [seed=20261214]
  uv run python -I scripts/m1/lb-011/agree.py ref     <graph> <pairs.csv> <ref.csv>
  uv run python -I scripts/m1/lb-011/agree.py compare <ref.csv> <swift_off.csv> <swift_on.csv> <out.json>
"""
import csv
import importlib.util
import json
import pathlib
import sys
import time

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("bidij", ROOT / "scripts/stage0/lb-003/bidij.py")
bidij = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bidij)


def sections(path):
    hdr = np.fromfile(path, "<u4", count=8)
    assert hdr[0].tobytes() == b"LBGR", "not a graph.md v1 file"
    count, n, m = int(hdr[2]), int(hdr[3]), int(hdr[4])
    tab = np.fromfile(path, np.dtype([("id", "<u4"), ("rs", "<u4"), ("off", "<u8"), ("len", "<u8"),
                                      ("crc", "<u4"), ("res", "<u4")]), count=count, offset=32)
    return n, m, {int(r["id"]): (int(r["off"]), int(r["len"])) for r in tab}


def read(path, sec, sid, dtype):
    off, length = sec[sid]
    return np.fromfile(path, dtype, count=length // np.dtype(dtype).itemsize, offset=off)


def load(path):
    n, m, sec = sections(path)
    edges = read(path, sec, 4, np.dtype([("target", "<u4"), ("w", "<u4"), ("rest", "V24")]))
    rev = read(path, sec, 6, np.dtype([("source", "<u4"), ("edge", "<u4")]))
    fo, ro = read(path, sec, 3, "<u4"), read(path, sec, 5, "<u4")
    w = edges["w"]
    return n, (fo.tolist(), edges["target"].tolist(), w.tolist(),
               ro.tolist(), rev["source"].tolist(), w[rev["edge"]].tolist())


def pairs(gpath, out, count=200, seed=20261214):
    n, _, sec = sections(gpath)
    ll = read(gpath, sec, 1, "<i4").reshape(n, 2) / 1e7
    rng = np.random.default_rng(seed)
    s, t = rng.integers(0, n, count), rng.integers(0, n, count)
    while (bad := s == t).any():
        t[bad] = rng.integers(0, n, int(bad.sum()))
    with open(out, "w") as f:
        f.write("idx,s,t,s_lat,s_lon,t_lat,t_lon\n")
        for i in range(count):
            f.write(f"{i},{s[i]},{t[i]},{ll[s[i], 0]:.7f},{ll[s[i], 1]:.7f},{ll[t[i], 0]:.7f},{ll[t[i], 1]:.7f}\n")
    print(f"wrote {count} pairs (seed {seed}) for n={n}")


def ref(gpath, ppath, out):
    t0 = time.perf_counter()
    n, arrays = load(gpath)
    df, db, touched = [bidij.INF] * n, [bidij.INF] * n, []
    print(f"python load n={n} s={time.perf_counter() - t0:.2f}", flush=True)
    with open(ppath) as f, open(out, "w") as o:
        o.write("idx,s,t,dist_ms,settled,query_ns\n")
        for r in csv.DictReader(f):
            q0 = time.perf_counter_ns()
            d, st = bidij.query(int(r["s"]), int(r["t"]), *arrays, df, db, touched)
            o.write(f"{r['idx']},{r['s']},{r['t']},{'inf' if d >= bidij.INF else d},{st},{time.perf_counter_ns() - q0}\n")


def compare(refp, offp, onp, out):
    R, OFF, ON = ({r["idx"]: r for r in csv.DictReader(open(p))} for p in (refp, offp, onp))
    num = lambda v: None if v == "inf" else int(v)
    mism = [i for i in R if num(R[i]["dist_ms"]) != num(OFF[i]["dist_ms"])]
    changed = [i for i in R if num(ON[i]["dist_ms"]) != num(OFF[i]["dist_ms"])]
    lower = [i for i in changed if num(ON[i]["dist_ms"]) is not None and num(OFF[i]["dist_ms"]) is not None
             and num(ON[i]["dist_ms"]) < num(OFF[i]["dist_ms"])]
    lost = [i for i in changed if num(ON[i]["dist_ms"]) is None]
    extra = [num(ON[i]["dist_ms"]) - num(OFF[i]["dist_ms"]) for i in changed if i not in lost and i not in lower]
    res = {"pairs": len(R), "unreachable_ref": sum(num(R[i]["dist_ms"]) is None for i in R),
           "restrictions_off_mismatches": len(mism), "mismatch_idx": mism[:20],
           "restrictions_on_changed": len(changed), "restrictions_on_lower_than_off": len(lower),
           "restrictions_on_became_unreachable": len(lost),
           "restrictions_on_extra_ms_median": float(np.median(extra)) if extra else 0.0,
           "restrictions_on_extra_ms_max": max(extra) if extra else 0}
    json.dump(res, open(out, "w"), indent=1)
    print(res)
    if mism or lower:
        sys.exit("AGREEMENT FAILURE")


if __name__ == "__main__":
    cmd, *a = sys.argv[1:]
    if cmd == "pairs":
        pairs(a[0], a[1], *(int(x) for x in a[2:4]))
    elif cmd == "ref":
        ref(*a)
    else:
        compare(*a)
