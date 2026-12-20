#!/usr/bin/env python3
"""Generate the PL-3 test sketches: rough hand-drawn-style polylines over North Carolina.

Each sketch starts from a list of real NC waypoints (plus optional loops and hairpin
spurs), is densified every ~400 m, then jittered by 100-500 m per vertex with a
smoothed random walk so it looks hand-drawn. Output is deterministic (fixed seeds).

Usage (repo root):
    uv run scripts/pl3/make_sketches.py
"""
import json
import math
import random
from pathlib import Path

R = 6371008.8
SPACING_M = 400.0
JITTER_MIN_M = 100.0
JITTER_MAX_M = 500.0
# Coverage: min/max of node coordinates in data/m3/north-carolina.graph (NODES section).
COVER_LAT = (33.8657534, 36.7201872)
COVER_LON = (-84.3748693, -75.4619494)

OUT_DIR = Path(__file__).resolve().parents[2] / "results" / "pl3" / "sketches"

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
DUC = (36.1846, -75.7476)   # Duck
COR = (36.4032, -75.8102)   # Corolla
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
    ("05-hwy12-outer-banks", [("pt", NAG), ("pt", KIT), ("pt", DUC), ("pt", DUC_RD1), ("pt", DUC_RD2), ("pt", COR)]),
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


def build_anchors(ops):
    """Expand path ops into a list of (x, y) metres in a local frame."""
    lat0, lon0 = ops[0][1]
    pts = []
    for op in ops:
        kind = op[0]
        if kind == "pt":
            pts.append(to_xy(*op[1], lat0, lon0))
        elif kind == "loop":
            cx, cy = pts[-1]
            r = op[1]
            pts.append((cx + r, cy))
            for k in range(1, 13):
                a = 2 * math.pi * k / 12
                pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
            pts.append((cx, cy))
        elif kind == "spur":
            cx, cy = pts[-1]
            b = math.radians(op[1])
            length = op[2]
            pts.append((cx + length * math.sin(b), cy + length * math.cos(b)))
            pts.append((cx, cy))
        else:
            raise ValueError(kind)
    return pts, lat0, lon0


def densify(pts, spacing):
    out = [pts[0]]
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        seg = math.hypot(x1 - x0, y1 - y0)
        n = max(1, round(seg / spacing))
        for i in range(1, n + 1):
            f = i / n
            out.append((x0 + f * (x1 - x0), y0 + f * (y1 - y0)))
    return out


def jitter(pts, rng):
    """Offset each vertex by 100-500 m; direction follows a random walk so the line wanders smoothly."""
    theta = rng.uniform(0, 2 * math.pi)
    out = []
    for x, y in pts:
        theta += rng.gauss(0, 0.6)
        m = rng.uniform(JITTER_MIN_M, JITTER_MAX_M)
        out.append((x + m * math.cos(theta), y + m * math.sin(theta)))
    return out


def make(index, name, ops):
    rng = random.Random(1000 + index)
    anchors, lat0, lon0 = build_anchors(ops)
    dense = densify(anchors, SPACING_M)
    rough = jitter(dense, rng)
    points = [to_ll(x, y, lat0, lon0) for x, y in rough]
    points = [[round(lat, 6), round(lon, 6)] for lat, lon in points]
    for lat, lon in points:
        if not (COVER_LAT[0] <= lat <= COVER_LAT[1] and COVER_LON[0] <= lon <= COVER_LON[1]):
            raise SystemExit(f"{name}: point {lat},{lon} outside NC graph coverage")
    return {"schema": "lowbridge.sketch.v1", "name": name, "points": points}


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for i, (name, ops) in enumerate(SKETCHES, start=1):
        doc = make(i, name, ops)
        path = OUT_DIR / f"{name}.json"
        path.write_text(json.dumps(doc, indent=0) + "\n")
        print(f"wrote {path.relative_to(OUT_DIR.parents[2])} ({len(doc['points'])} points)")


if __name__ == "__main__":
    main()
