"""Stratified trip sample on a graph (LB-193), used until the 500-trip set of LB-192 is committed.

  python3 tests/rq/make_sample.py data/m5/north-carolina.graph tests/rq/sample200.json [--per-bucket 40] [--seed 193]

Five straight-line distance buckets (1-5, 5-15, 15-50, 50-150, 150-400 km), `per-bucket` trips each, origin and
destination at random nodes of primary..tertiary roads, every third trip a loaded 5-axle tractor-trailer (the rest cars).
Deterministic for a seed and graph. Run the detectors over it with:
  python3 tests/rq/weird_routes.py --graph data/m5/north-carolina.graph --trips tests/rq/sample200.json --report-only
"""
import argparse
import json
import random
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from weird_routes import FileGraph, haversine_m  # noqa: E402

BUCKETS = [(1, 5), (5, 15), (15, 50), (50, 150), (150, 400)]
TRUCK = {"hgv": True, "articulated": True, "height_m": 4.11, "width_m": 2.59, "length_m": 16.15, "weight_kg": 36000, "axles": 5}
DEPARTURE = "2026-12-16T10:00:00-05:00"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("graph")
    ap.add_argument("out")
    ap.add_argument("--per-bucket", type=int, default=40)
    ap.add_argument("--seed", type=int, default=193)
    a = ap.parse_args()
    g, rnd = FileGraph(a.graph), random.Random(a.seed)
    nodes = g.g.sec["NODES"][1]
    pts = []
    while len(pts) < 30000:
        e = g.edge(rnd.randrange(g.m))
        if 2 <= e.road_class <= 6:
            lat, lon = struct.unpack_from("<ii", nodes, 8 * e.source)
            pts.append({"lat": round(lat / 1e7, 5), "lon": round(lon / 1e7, 5)})
    trips = []
    for bi, (lo, hi) in enumerate(BUCKETS):
        for k in range(a.per_bucket):
            for _ in range(100000):
                o, d = rnd.choice(pts), rnd.choice(pts)
                if lo * 1000 <= haversine_m(o, d) < hi * 1000:
                    break
            else:
                sys.exit(f"no pair in bucket {lo}-{hi} km")
            truck = (len(trips) % 3 == 2)
            req = {"origin": o, "destination": d, "departure_time": DEPARTURE}
            if truck:
                req["vehicle"] = dict(TRUCK)
            trips.append({"name": f"{'truck' if truck else 'car'} {lo}-{hi} km #{k + 1}", "request": req})
    Path(a.out).write_text("[\n" + ",\n".join("  " + json.dumps(t) for t in trips) + "\n]\n")
    print(f"{len(trips)} trips -> {a.out}")


if __name__ == "__main__":
    main()
