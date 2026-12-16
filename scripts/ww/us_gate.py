"""WW-20: the reference side of the border gate (results/ww/WW-20.md).

  uv run python scripts/ww/us_gate.py merge a.osm.pbf b.osm.pbf out.osm.pbf     one extract from two, objects in both written once
  uv run python scripts/ww/us_gate.py cut   whole.graph out/                    cells of a whole graph at the production levels, no shape files
  uv run python scripts/ww/us_gate.py trips whole.graph trips.json              random trips across the North Carolina / Virginia line

The gate itself is: build the merged extract with engine.build, compare `cut`'s cells with the block-built ones
(scripts/ww/compare_cells.py), then run `lowbridge-cells gate whole.graph <block-built cells> trips.json out`.
"""
import argparse
import json
import math
import sys
from pathlib import Path

import numpy as np
import osmium

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import cells_v1 as C  # noqa: E402


def merge(a):
    mr = osmium.MergeInputReader()
    for f in a.inputs:
        mr.add_file(f)
    w = osmium.SimpleWriter(a.out, overwrite=True)
    mr.apply(w, simplify=True)
    w.close()


def cut(a):
    whole = C.Whole(a.graph)
    dup, ordinal = whole.edge_key_report()
    stats = {"written": 0, "unchanged": 0}
    for name, (zoom, cutoff) in C.LEVELS.items():
        mask = np.ones(whole.m, bool) if cutoff is None else whole.e["rc"] <= cutoff
        rows = C.build_level(whole, mask, name, zoom, a.out, ordinal, {}, stats, shapes=False)
        print(f"{name}: {len(rows)} cells", flush=True)


def trips(a):
    w = C.Whole(a.graph)
    rng = np.random.default_rng(a.seed)
    lat, lon = w.lat, w.lon
    band = (lon > -81.6) & (lon < -76.2)
    line = 36.545  # the state line is within a few km of this everywhere in the band

    def pool(lo, hi):
        return np.flatnonzero(band & (lat > lo) & (lat < hi))

    def km(i, j):
        return math.hypot((lat[i] - lat[j]) * 110.574, (lon[i] - lon[j]) * 111.32 * math.cos(math.radians(lat[i])))

    out = [{"id": "durham-richmond", "stratum": "named", "mode": "car", "origin": {"lat": 35.9940, "lon": -78.8986}, "destination": {"lat": 37.5407, "lon": -77.4360}},
           {"id": "richmond-durham", "stratum": "named", "mode": "car", "origin": {"lat": 37.5407, "lon": -77.4360}, "destination": {"lat": 35.9940, "lon": -78.8986}}]
    plan = [("local", 20, (line - .12, line - .03), (line + .03, line + .12), 0, 40), ("regional", 25, (35.9, line - .08), (line + .08, 37.2), 40, 160),
            ("long", 15, (35.0, 36.1), (37.1, 38.3), 160, 380)]
    for stratum, n, south, north, dmin, dmax in plan:
        S, N_ = pool(*south), pool(*north)
        got = 0
        while got < n:
            i, j = int(rng.choice(S)), int(rng.choice(N_))
            if not dmin <= km(i, j) <= dmax:
                continue
            if rng.random() < 0.5:
                i, j = j, i
            out.append({"id": f"{stratum}{got:02d}", "stratum": stratum, "mode": "truck" if got % 8 == 7 else "car",
                        "origin": {"lat": float(lat[i]), "lon": float(lon[i])}, "destination": {"lat": float(lat[j]), "lon": float(lon[j])}})
            got += 1
    truck = json.loads((ROOT / "tests" / "rq" / "trips500.json").read_text())["truck_profile"]
    Path(a.out).write_text(json.dumps({"truck_profile": truck, "trips": out}, indent=1))
    print(f"{len(out)} trips")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("merge"); s.add_argument("inputs", nargs=2); s.add_argument("out")
    s = sub.add_parser("cut"); s.add_argument("graph"); s.add_argument("out")
    s = sub.add_parser("trips"); s.add_argument("graph"); s.add_argument("out"); s.add_argument("--seed", type=int, default=2020)
    a = p.parse_args()
    {"merge": merge, "cut": cut, "trips": trips}[a.cmd](a)
