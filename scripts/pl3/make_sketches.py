#!/usr/bin/env python3
"""Generate the PL-3 test sketches: rough hand-drawn-style polylines that follow real roads in North Carolina.

How a sketch is made (deterministic: fixed seeds, fixed departure time):
  1. Waypoints: a list of real NC places, plus optional loops (a ring of waypoints around the previous place) and
     hairpin spurs (out and back along a bearing), see SKETCHES below.
  2. Road trace: each consecutive pair of waypoints is routed on the NC graph with the Lowbridge engine itself
     (`lowbridge-route batch`, the same router the app uses). The concatenated route geometry is the trace, so
     every point of it is on a drivable road.
  3. Thinning: keep every waypoint (including loop and spur tips) and otherwise a vertex every 2 to 5 km along the
     trace, like a person drawing with a finger. A vertex is added where the straight chord would otherwise sit more
     than SAG_MAX_M from the road (a person draws the bend).
  4. Jitter: every kept vertex moves 100 to 500 m, in a direction that drifts as a random walk.
So the sketches follow roads by construction: before jitter every point is on a road, after jitter within 500 m of
one (checked below). Hence a snapper has a fair chance; a failure is the snapper's, not the sketch's.
The format is lowbridge.sketch.v1 (unchanged). The generator also scores the untouched road trace against each
sketch with score_sketch.py: that is the best possible route ("oracle"), so a sketch whose oracle fails the
thresholds could not be passed by any snapper.

Needs the NC graph (data/m3/north-carolina.graph, not in git) and a release build of the router:
    (cd engine/swift/LowbridgeEngine && swift build -c release)
Usage (repo root):
    uv run scripts/pl3/make_sketches.py [--graph G] [--bin B] [--out DIR] [--table]
    --table prints the README table (length, points, oracle score).
"""
import argparse
import importlib.util
import json
import math
import random
import subprocess
import sys
import tempfile
from pathlib import Path

R = 6371008.8
THIN_MIN_M, THIN_MAX_M = 2000.0, 5000.0   # spacing of kept vertices along the road
SAG_MAX_M = 600.0                         # max distance of the road from the chord between two kept vertices
JITTER_MIN_M = 100.0
JITTER_MAX_M = 500.0
DEPARTURE = "2026-12-15T12:00:00-05:00"   # fixed, so time-conditional restrictions do not change the trace
# Coverage: min/max of node coordinates in data/m3/north-carolina.graph (NODES section).
COVER_LAT = (33.8657534, 36.7201872)
COVER_LON = (-84.3748693, -75.4619494)

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "results" / "pl3" / "sketches"
DEFAULT_GRAPH = ROOT / "data" / "m3" / "north-carolina.graph"
DEFAULT_BIN = ROOT / "engine" / "swift" / "LowbridgeEngine" / ".build" / "release" / "lowbridge-route"

# Named places (approximate city centres, WGS84).
RAL = (35.7796, -78.6382)   # Raleigh
DUR = (35.9940, -78.8986)   # Durham
CHH = (35.9132, -79.0558)   # Chapel Hill
CLT = (35.2271, -80.8431)   # Charlotte
GSO = (36.0726, -79.7920)   # Greensboro
WSM = (36.0999, -80.2442)   # Winston-Salem
MTA = (36.4993, -80.6073)   # Mount Airy
AVL = (35.5951, -82.5515)   # Asheville
BLR = (36.1343, -81.6737)   # Blowing Rock
BOO = (36.2168, -81.6746)   # Boone
LIN = (36.1607, -81.9409)   # Linville
MAR = (35.6823, -82.0051)   # Marion
MOR = (35.7454, -81.6848)   # Morganton
ILM = (34.2257, -77.9447)   # Wilmington
WRB = (34.2093, -77.7966)   # Wrightsville Beach
CAB = (34.0580, -77.8930)   # Carolina Beach
FTF = (33.9873, -77.9163)   # Fort Fisher
NAG = (35.9573, -75.6240)   # Nags Head
KIT = (36.0626, -75.7049)   # Kitty Hawk
DUC = (36.1846, -75.7476)   # Duck (unused: no routable edge within 500 m of this point)
COR = (36.4032, -75.8102)   # Corolla (unused: no routable edge within 500 m of this point)
CLI = (34.9980, -78.3286)   # Clinton
SAL = (35.6700, -80.4742)   # Salisbury
MHC = (34.7229, -76.7261)   # Morehead City
KIN = (35.2627, -77.5816)   # Kinston
GOL = (35.3849, -77.9936)   # Goldsboro
NBE = (35.1085, -77.0441)   # New Bern
HAV = (34.8790, -76.9010)   # Havelock
HWY421 = (34.1453, -77.8607)  # Hwy 421 south of Wilmington (on road)
DUC_RD1 = (36.2904, -75.7980)  # NC 12 north of Duck (on road)
DUC_RD2 = (36.3208, -75.8086)  # NC 12 south of Corolla (on road)

# Path ops: ("pt", (lat, lon)) | ("loop", radius_m) | ("spur", bearing_deg, length_m).
# "loop" circles the previous point; "spur" goes out and back from the previous point.
SKETCHES = [
    ("01-raleigh-durham", [("pt", RAL), ("pt", DUR)]),
    ("02-durham-chapel-hill-spur", [("pt", DUR), ("pt", CHH), ("spur", 90, 3000)]),
    ("03-triangle-loop", [("pt", RAL), ("pt", DUR), ("loop", 1500), ("pt", CHH), ("pt", RAL)]),
    ("04-wilmington-beaches", [("pt", ILM), ("pt", HWY421), ("pt", CAB), ("pt", FTF), ("pt", ILM)]),
    ("05-hwy12-outer-banks", [("pt", NAG), ("pt", KIT), ("pt", DUC_RD1), ("pt", DUC_RD2)]),
    ("06-i40-wilmington-raleigh", [("pt", ILM), ("pt", CLI), ("pt", RAL)]),
    ("07-i85-charlotte-greensboro", [("pt", CLT), ("pt", SAL), ("pt", GSO)]),
    ("08-blue-ridge-asheville-loop", [("pt", AVL), ("pt", MAR), ("pt", MOR), ("pt", BLR), ("pt", BOO),
                                      ("spur", 225, 5000), ("pt", LIN), ("pt", AVL)]),
    ("09-greensboro-mount-airy-loop", [("pt", GSO), ("pt", WSM), ("pt", MTA), ("loop", 2000), ("pt", GSO)]),
    ("10-morehead-kinston-raleigh-durham", [("pt", MHC), ("pt", HAV), ("pt", NBE), ("pt", KIN), ("pt", GOL), ("pt", RAL), ("pt", DUR)]),
]


def to_xy(lat, lon, lat0, lon0):
    return (R * math.radians(lon - lon0) * math.cos(math.radians(lat0)),
            R * math.radians(lat - lat0))


def to_ll(x, y, lat0, lon0):
    return (lat0 + math.degrees(y / R),
            lon0 + math.degrees(x / (R * math.cos(math.radians(lat0)))))


def expand_waypoints(ops):
    """Path ops -> (waypoints [(lat, lon)], names of the ones to keep as sketch vertices = all of them)."""
    lat0, lon0 = ops[0][1]
    wps = []
    for op in ops:
        kind = op[0]
        if kind == "pt":
            wps.append(op[1])
        elif kind == "loop":      # a ring of 8 waypoints around the previous one, then back to it
            cx, cy = to_xy(*wps[-1], lat0, lon0)
            r = op[1]
            for k in range(8):
                a = 2 * math.pi * k / 8
                wps.append(to_ll(cx + r * math.cos(a), cy + r * math.sin(a), lat0, lon0))
            wps.append(wps[-9])
        elif kind == "spur":      # out along a bearing and back
            cx, cy = to_xy(*wps[-1], lat0, lon0)
            b = math.radians(op[1])
            wps.append(to_ll(cx + op[2] * math.sin(b), cy + op[2] * math.cos(b), lat0, lon0))
            wps.append(wps[-2])
        else:
            raise ValueError(kind)
    return wps


def route_legs(wps, graph, binary):
    """Route each consecutive waypoint pair with the engine. Returns (trace [(lat, lon)], key indices into the trace)."""
    with tempfile.TemporaryDirectory() as td:
        req, resp = Path(td) / "req.jsonl", Path(td) / "resp.jsonl"
        with open(req, "w") as f:
            for a, b in zip(wps, wps[1:]):
                f.write(json.dumps({"origin": {"lat": a[0], "lon": a[1]}, "destination": {"lat": b[0], "lon": b[1]},
                                    "departure_time": DEPARTURE, "options": {"units": "metric"}}) + "\n")
        r = subprocess.run([str(binary), "batch", str(graph), str(req), str(resp)], capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(f"lowbridge-route batch failed: {r.stdout}{r.stderr}")
        lines = [json.loads(x) for x in resp.read_text().splitlines()]
    trace, keys = [], [0]
    for i, d in enumerate(lines):
        if d.get("status") != "ok":
            raise SystemExit(f"leg {i} ({wps[i]} -> {wps[i + 1]}): {d}")
        for lon, lat in d["route"]["geometry"]["coordinates"]:
            if not trace or trace[-1] != (lat, lon):
                trace.append((lat, lon))
        keys.append(len(trace) - 1)
    return trace, keys


def thin(xy, keys, rng):
    """Indices to keep: all key indices, a vertex every 2-5 km between them, plus bend vertices (SAG_MAX_M)."""
    cum = [0.0]
    for (x0, y0), (x1, y1) in zip(xy, xy[1:]):
        cum.append(cum[-1] + math.hypot(x1 - x0, y1 - y0))
    keep = set(keys) | {0, len(xy) - 1}
    ks = sorted(keep)
    for a, b in zip(ks, ks[1:]):
        pos = a
        while True:
            target = cum[pos] + rng.uniform(THIN_MIN_M, THIN_MAX_M)
            i = next((j for j in range(pos + 1, b + 1) if cum[j] >= target), b)
            if i >= b or cum[b] - cum[i] < THIN_MIN_M / 2:
                break
            keep.add(i)
            pos = i
    changed = True
    while changed:                # bends: add the road vertex farthest from the chord while it exceeds SAG_MAX_M
        changed = False
        ks = sorted(keep)
        for a, b in zip(ks, ks[1:]):
            far, at = 0.0, None
            for j in range(a + 1, b):
                d = seg_dist(xy[j], xy[a], xy[b])
                if d > far:
                    far, at = d, j
            if far > SAG_MAX_M:
                keep.add(at)
                changed = True
    return sorted(keep)


def seg_dist(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    l2 = dx * dx + dy * dy
    t = 0.0 if l2 == 0 else min(max(((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2, 0.0), 1.0)
    return math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy)


def jitter(pts, rng):
    """Offset each vertex by 100-500 m; direction follows a random walk so the line wanders smoothly."""
    theta = rng.uniform(0, 2 * math.pi)
    out = []
    for x, y in pts:
        theta += rng.gauss(0, 0.6)
        m = rng.uniform(JITTER_MIN_M, JITTER_MAX_M)
        out.append((x + m * math.cos(theta), y + m * math.sin(theta)))
    return out


def make(index, name, ops, graph=DEFAULT_GRAPH, binary=DEFAULT_BIN, seed_base=1000):
    """Returns (sketch doc, road trace [[lat, lon]], max distance of a sketch point from the trace in m)."""
    rng = random.Random(seed_base + index)
    wps = expand_waypoints(ops)
    trace, keys = route_legs(wps, graph, binary)
    lat0, lon0 = trace[0]
    xy = [to_xy(la, lo, lat0, lon0) for la, lo in trace]
    kept = thin(xy, keys, rng)
    rough = jitter([xy[i] for i in kept], rng)
    points = [[round(la, 6), round(lo, 6)] for la, lo in (to_ll(x, y, lat0, lon0) for x, y in rough)]
    for lat, lon in points:
        if not (COVER_LAT[0] <= lat <= COVER_LAT[1] and COVER_LON[0] <= lon <= COVER_LON[1]):
            raise SystemExit(f"{name}: point {lat},{lon} outside NC graph coverage")
    # Every sketch point must be near the road trace (it is the kept vertex plus at most 500 m of jitter).
    far = max(near_trace(p, xy) for p in rough)
    if far > JITTER_MAX_M + 1:
        raise SystemExit(f"{name}: a sketch point is {far:.0f} m from the road trace")
    return {"schema": "lowbridge.sketch.v1", "name": name, "points": points}, [list(p) for p in trace], far


def near_trace(p, xy):
    """Distance from p to the polyline xy, using a coarse cull first (traces have thousands of vertices)."""
    best = float("inf")
    for a, b in zip(xy, xy[1:]):
        if min(a[0], b[0]) - best > p[0] or max(a[0], b[0]) + best < p[0] or min(a[1], b[1]) - best > p[1] or max(a[1], b[1]) + best < p[1]:
            continue
        best = min(best, seg_dist(p, a, b))
    return best


def load_scorer():
    spec = importlib.util.spec_from_file_location("score_sketch", Path(__file__).with_name("score_sketch.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--graph", default=str(DEFAULT_GRAPH))
    ap.add_argument("--bin", default=str(DEFAULT_BIN))
    ap.add_argument("--out", default=str(OUT_DIR))
    ap.add_argument("--table", action="store_true", help="print the README table")
    a = ap.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    sc = load_scorer()
    rows = []
    for i, (name, ops) in enumerate(SKETCHES, start=1):
        doc, trace, far = make(i, name, ops, a.graph, a.bin)
        (out / f"{name}.json").write_text(json.dumps(doc, indent=0) + "\n")
        m = sc.score(doc["points"], trace)   # oracle: the untouched road trace is the best route
        rows.append((name, m, len(doc["points"]), len(trace), far))
        print(f"wrote {name}.json ({len(doc['points'])} points, trace {len(trace)} vertices)", file=sys.stderr)
    if a.table:
        print("| Sketch | Length (km) | Points | Oracle mean (m) | Oracle Hausdorff (m) | Oracle detour |\n|---|---|---|---|---|---|")
        for name, m, n, _, _ in rows:
            print(f"| {name} | {m['sketch_length_m'] / 1000:.1f} | {n} | {m['mean_m']:.0f} | {m['hausdorff_m']:.0f} | {m['detour_ratio']:.2f} |")


if __name__ == "__main__":
    main()
