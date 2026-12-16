"""LB-192: generate the 500-trip comparison set (tests/rq/trips500.json). Seeded, so the set is reproducible; the file is committed.

Endpoints are Lowbridge graph nodes on public, unrestricted roads (primary to residential, no service/track/ferry/destination-only
edges), so every endpoint is on a drivable road by construction. A candidate pair is kept only if the Lowbridge engine itself routes it
and its route distance falls in the stratum's range (the engine is used as a filter, its numbers are not stored).

  uv run python scripts/rq/make_trips.py [--graph data/m5/north-carolina.graph] [--engine <lowbridge-route>] [--out tests/rq/trips500.json]
"""
import argparse
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
from scipy.spatial import cKDTree

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tests.graphfile import Graph  # noqa: E402

SEED = 192
# stratum: (route distance range km, straight-line range km to sample, car count, truck count)
STRATA = {
    "city": ((0.5, 10), (0.8, 7), 112, 0),
    "suburban": ((10, 30), (7, 22), 113, 10),
    "highway": ((30, 150), (25, 115), 113, 20),
    "cross_state": ((150, 2000), (125, 450), 112, 20),
}
# Valhalla truck costing vs our hgv profile: a US 5-axle tractor-trailer at the federal limits (13 ft 6 in, 8 ft 6 in, 53 ft trailer
# in a 75 ft overall length is not legal everywhere; 21.9 m is a common tractor plus 53 ft trailer, 80,000 lb gross).
TRUCK = {"height_m": 4.11, "width_m": 2.59, "length_m": 21.9, "weight_kg": 36287, "axles": 5, "axle_load_kg": 9070,
         "hgv": True, "articulated": True, "hazmat": False}


def eligible_nodes(g, truck):
    nodes = np.frombuffer(g.sec["NODES"][1], dtype="<i4").reshape(-1, 2) / 1e7  # lat, lon
    first = np.frombuffer(g.sec["FWD_FIRST_OUT"][1], dtype="<u4")
    e = np.frombuffer(g.sec["EDGES"][1], dtype=np.dtype([("t", "<u4"), ("w", "<u4"), ("len", "<u4"), ("gf", "<u4"), ("attr", "<u4"),
                                                         ("label", "<u4"), ("gc", "<u2"), ("flags", "<u2"), ("rc", "u1"), ("sp", "u1"), ("r", "<u2")]))
    access = np.frombuffer(g.sec["EDGE_ATTRS"][1], dtype=np.dtype([("x", "<u2", 6), ("access", "<u2"), ("y", "u1", 2), ("z", "<u4", 2), ("c", "<u2"), ("p", "u1", 6)])) ["access"]
    ok_class = (e["rc"] >= 2) & (e["rc"] <= (4 if truck else 6)) & ((e["flags"] & 16) == 0) & (access[e["attr"]] == 0)
    deg = np.diff(first.astype(np.int64))
    src = np.repeat(np.arange(len(deg)), deg)
    bad = np.zeros(len(deg), dtype=np.int64)
    np.add.at(bad, src, (~ok_class).astype(np.int64))
    good = (deg >= 2) & (bad == 0)
    return nodes, np.nonzero(good)[0]


def candidates(rng, nodes, idx, straight, n):
    pts = nodes[idx]
    k = 111.195
    xy = np.column_stack([pts[:, 0] * k, pts[:, 1] * k * math.cos(math.radians(35.5))])
    tree = cKDTree(xy)
    out = []
    for _ in range(n):
        i = rng.integers(len(idx))
        d = rng.uniform(*straight)
        th = rng.uniform(0, 2 * math.pi)
        tgt = xy[i] + d * np.array([math.cos(th), math.sin(th)])
        dist, j = tree.query(tgt)
        if dist > 3 or j == i:  # the sampled spot is outside NC or off the roads
            continue
        out.append((pts[i], pts[j], float(np.hypot(*(xy[i] - xy[j])))))
    return out


def engine_filter(engine, graph, cands, vehicle):
    with tempfile.TemporaryDirectory() as td:
        req, resp = Path(td, "r.jsonl"), Path(td, "o.jsonl")
        with open(req, "w") as f:
            for a, b, _ in cands:
                r = {"origin": {"lat": round(a[0], 6), "lon": round(a[1], 6)}, "destination": {"lat": round(b[0], 6), "lon": round(b[1], 6)}}
                if vehicle:
                    r["vehicle"] = vehicle
                f.write(json.dumps(r) + "\n")
        subprocess.run([engine, "batch", graph, str(req), str(resp)], check=True, stdout=subprocess.DEVNULL)
        res = []
        for line in open(resp):
            d = json.loads(line)
            res.append(d["route"]["distance_m"] / 1000 if d.get("status") == "ok" else None)
        return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--graph", default=str(ROOT / "data/m5/north-carolina.graph"))
    ap.add_argument("--engine", default=str(ROOT / "engine/swift/LowbridgeEngine/.build/release/lowbridge-route"))
    ap.add_argument("--out", default=str(ROOT / "tests/rq/trips500.json"))
    ap.add_argument("--seed", type=int, default=SEED, help="RNG seed (default 192 = the committed trips500.json)")
    ap.add_argument("--scale", type=int, default=1, help="multiply every stratum's count (6 = 3,000 trips with the same mix)")
    a = ap.parse_args()
    g = Graph(a.graph)
    rng = np.random.default_rng(a.seed)
    trips = []
    for truck in (False, True):
        nodes, idx = eligible_nodes(g, truck)
        for name, (rng_km, straight, n_car, n_truck) in STRATA.items():
            want = (n_truck if truck else n_car) * a.scale
            if not want:
                continue
            kept = []
            while len(kept) < want:
                cands = candidates(rng, nodes, idx, straight, 4 * want)
                dists = engine_filter(a.engine, a.graph, cands, TRUCK if truck else None)
                for (p, q, s), d in zip(cands, dists):
                    if d is not None and rng_km[0] <= d < rng_km[1] and len(kept) < want:
                        kept.append((p, q, s))
            for p, q, s in kept:
                trips.append({"id": f"{'t' if truck else 'c'}{len(trips) + 1:03d}", "stratum": name, "mode": "truck" if truck else "car",
                              "origin": {"lat": round(float(p[0]), 6), "lon": round(float(p[1]), 6)},
                              "destination": {"lat": round(float(q[0]), 6), "lon": round(float(q[1]), 6)}, "straight_km": round(s, 1)})
    doc = {"seed": a.seed, "source": "Lowbridge NC graph nodes on primary..residential roads; see scripts/rq/make_trips.py",
           "strata_km": {k: v[0] for k, v in STRATA.items()}, "truck_profile": TRUCK, "trips": trips}
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    Path(a.out).write_text(json.dumps(doc, indent=0) + "\n")
    print(len(trips), "trips")


if __name__ == "__main__":
    main()
