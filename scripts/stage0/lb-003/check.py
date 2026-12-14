"""LB-003 step 4: correctness. Swift vs Python distances on every pair both ran;
spot-check against scipy.sparse.csgraph.dijkstra (one-directional) on the first
K pairs (also records scipy's per-query time, labelled as a reference only).

Usage: uv run --with scipy python -I check.py <graph.bin> <swift.csv> <python.csv> <out.json> [K=20]
"""
import csv
import json
import sys
import time

import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import dijkstra


def read(p):
    with open(p) as f:
        return {int(r["idx"]): r for r in csv.DictReader(f)}


def main(gpath, sw, py, out, K=20):
    S, P = read(sw), read(py)
    common = sorted(set(S) & set(P))
    mism = [i for i in common if (S[i]["dist_ms"], S[i]["s"], S[i]["t"]) !=
            (P[i]["dist_ms"], P[i]["s"], P[i]["t"])]
    # settled counts can legitimately differ by heap tie-breaking (informational only)
    sdiff = [i for i in common if S[i]["settled"] != P[i]["settled"]]
    hdr = np.fromfile(gpath, "<u4", count=4)
    n, m = int(hdr[2]), int(hdr[3])
    a = np.fromfile(gpath, "<u4", count=n + 1 + 2 * m, offset=16)
    G = csr_matrix((a[n + 1 + m:].astype(np.float64), a[n + 1:n + 1 + m].astype(np.int32),
                    a[:n + 1].astype(np.int64)), shape=(n, n))
    spot = []
    for i in sorted(S)[:K]:
        s, t = int(S[i]["s"]), int(S[i]["t"])
        t0 = time.perf_counter()
        d = dijkstra(G, directed=True, indices=s)[t]
        dt = time.perf_counter() - t0
        spot.append({"idx": i, "s": s, "t": t, "scipy_ms": int(d), "swift_ms": int(S[i]["dist_ms"]),
                     "python_ms": int(P[i]["dist_ms"]) if i in P else None,
                     "match": int(d) == int(S[i]["dist_ms"]) and (i not in P or int(d) == int(P[i]["dist_ms"])),
                     "scipy_full_sssp_s": dt})
    res = {"pairs_swift": len(S), "pairs_python": len(P), "pairs_compared": len(common),
           "swift_python_mismatches": len(mism), "mismatch_idx": mism[:20],
           "distances_identical": len(mism) == 0,
           "settled_count_differences": len(sdiff),
           "scipy_spot_checks": len(spot), "scipy_spot_mismatches": sum(not r["match"] for r in spot),
           "scipy_full_sssp_s_median": float(np.median([r["scipy_full_sssp_s"] for r in spot])),
           "spot": spot}
    json.dump(res, open(out, "w"), indent=1)
    print({k: v for k, v in res.items() if k != "spot"})
    if res["swift_python_mismatches"] or res["scipy_spot_mismatches"]:
        sys.exit("DISTANCE MISMATCH")


if __name__ == "__main__":
    main(*sys.argv[1:5], *(int(x) for x in sys.argv[5:6]))
