"""LB-003 step 3a: plain bidirectional Dijkstra in pure Python (heapq).

Usage: uv run python -I bidij.py <graph.bin> <pairs.bin> <out.csv> [n_trips|0=load only]

numpy is used ONLY to read the binary file; arrays are converted to Python
lists and the search loop is pure Python. Algorithm is identical to bidij.swift:
expand the side whose heap top is smaller (ties -> forward), lazy deletion,
relax with mu = min(mu, d + w + dist_other[v]), stop when topF + topB >= mu.
"settled" = non-stale pops, both directions.
Output CSV: idx,s,t,dist_ms,settled,query_ns. Prints load time.
"""
import sys
import time
from heapq import heappop, heappush

import numpy as np

INF = 1 << 62


def load(path):
    hdr = np.fromfile(path, "<u4", count=4)
    assert bytes(hdr[:1].tobytes()) == b"LBG1"
    n, m = int(hdr[2]), int(hdr[3])
    a = np.fromfile(path, "<u4", count=2 * (n + 1) + 4 * m, offset=16)
    i = 0
    out = []
    for size in (n + 1, m, m, n + 1, m, m):
        out.append(a[i:i + size].tolist()); i += size
    return n, m, out


def query(s, t, fo, ft, fw, ro, rt, rw, df, db, touched):
    if s == t:
        return 0, 0
    df[s] = 0; db[t] = 0
    touched.append(s); touched.append(t)
    hf = [(0, s)]; hb = [(0, t)]
    mu = INF
    settled = 0
    while hf and hb:
        kf = hf[0][0]; kb = hb[0][0]
        if kf + kb >= mu:
            break
        if kf <= kb:
            d, u = heappop(hf)
            if d > df[u]:
                continue
            settled += 1
            for e in range(fo[u], fo[u + 1]):
                v = ft[e]; nd = d + fw[e]
                if nd < df[v]:
                    if df[v] == INF:
                        touched.append(v)
                    df[v] = nd
                    heappush(hf, (nd, v))
                ob = db[v]
                if ob != INF and nd + ob < mu:
                    mu = nd + ob
        else:
            d, u = heappop(hb)
            if d > db[u]:
                continue
            settled += 1
            for e in range(ro[u], ro[u + 1]):
                v = rt[e]; nd = d + rw[e]
                if nd < db[v]:
                    if db[v] == INF:
                        touched.append(v)
                    db[v] = nd
                    heappush(hb, (nd, v))
                of = df[v]
                if of != INF and nd + of < mu:
                    mu = nd + of
    for v in touched:
        df[v] = INF; db[v] = INF
    touched.clear()
    return mu, settled


def main(gpath, ppath, out, ntrips):
    t0 = time.perf_counter()
    n, m, (fo, ft, fw, ro, rt, rw) = load(gpath)
    df = [INF] * n; db = [INF] * n
    load_s = time.perf_counter() - t0
    print(f"python load n={n} m={m} load_s={load_s:.3f}", flush=True)
    if ntrips == 0:
        return
    pr = np.fromfile(ppath, "<u4")
    cnt = int(pr[0]); pairs = pr[1:].reshape(cnt, 2).tolist()
    touched = []
    with open(out, "w") as f:
        f.write("idx,s,t,dist_ms,settled,query_ns\n")
        for i, (s, t) in enumerate(pairs[:ntrips]):
            q0 = time.perf_counter_ns()
            d, st = query(s, t, fo, ft, fw, ro, rt, rw, df, db, touched)
            q1 = time.perf_counter_ns()
            f.write(f"{i},{s},{t},{d},{st},{q1 - q0}\n")
            if i % 50 == 0:
                print(f"  {i} dist={d} settled={st} ms={(q1 - q0) / 1e6:.1f}", flush=True)
                f.flush()
    print(f"python done {min(ntrips, cnt)} trips, wall_s={time.perf_counter() - t0:.1f}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]) if len(sys.argv) > 4 else 1000)
