"""Route 10 city and 10 highway trips on the NC graph and count the flow tiles each one needs (no tile fetched)."""
import json
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from graph import Graph  # noqa: E402
from tomtom import tile_of  # noqa: E402

# (name, (lat, lon), (lat, lon)); highway endpoints are snapped to the nearest motorway node.
HIGHWAY = [
    ("Durham-Raleigh (I-40)", (35.90, -78.86), (35.80, -78.69)),
    ("Chapel Hill-Cary", (35.91, -79.05), (35.79, -78.78)),
    ("Durham-Greensboro", (36.00, -78.90), (36.07, -79.79)),
    ("Raleigh-Fayetteville", (35.78, -78.64), (35.05, -78.88)),
    ("Raleigh-Rocky Mount", (35.78, -78.64), (35.94, -77.79)),
    ("Durham-Burlington", (36.00, -78.90), (36.10, -79.44)),
    ("Raleigh-Wilson", (35.78, -78.64), (35.72, -77.92)),
    ("Raleigh-Charlotte", (35.78, -78.64), (35.23, -80.84)),
    ("Durham-Winston-Salem", (36.00, -78.90), (36.10, -80.24)),
    ("Raleigh-Benson", (35.78, -78.64), (35.50, -78.35)),
]


def densify(pts, step_m=100.0):
    out = [pts[0]]
    for (a, b), (c, d) in zip(pts, pts[1:]):
        dist = math.hypot((d - b) * 111320 * math.cos(math.radians(a)), (c - a) * 110574)
        k = max(1, int(dist // step_m))
        for i in range(1, k + 1):
            out.append((a + (c - a) * i / k, b + (d - b) * i / k))
    return out


def route_points(g, path):
    pts = []
    for eid in path:
        pts += g.polyline(eid)
    return pts


def tiles_for(pts, z, margin_m=0.0):
    """Tiles the polyline touches (and, with a margin, tiles within margin_m of it)."""
    s = set()
    dlat = margin_m / 110574
    for lat, lon in densify(pts, 100.0):
        dlon = margin_m / (111320 * math.cos(math.radians(lat)))
        for la in (lat - dlat, lat, lat + dlat):
            for lo in (lon - dlon, lon, lon + dlon):
                s.add(tile_of(la, lo, z))
    return s


def main():
    g = Graph("data/m5/north-carolina.graph")
    csr, order = g.router()
    motor = np.unique(g.src[g.e["rc"] == 0])

    def near(lat, lon, nodes):
        d = (g.nlat[nodes] - lat) ** 2 + ((g.nlon[nodes] - lon) * math.cos(math.radians(lat))) ** 2
        return int(nodes[np.argmin(d)])
    trips = []
    for t in json.load(open("tests/regression/trips.json")):
        if t["name"].startswith("car ") and len(trips) < 10:
            o, d = t["request"]["origin"], t["request"]["destination"]
            trips.append(("city", t["name"][4:], g.nearest_node(o["lat"], o["lon"]), g.nearest_node(d["lat"], d["lon"])))
    for name, o, d in HIGHWAY:
        trips.append(("highway", name, near(*o, motor), near(*d, motor)))
    zooms = [10, 11, 12, 13, 14, 15]
    rows = []
    for kind, name, a, b in trips:
        path = g.route(csr, order, a, b)
        pts = route_points(g, path)
        km = float(g.e["length_dm"][path].sum()) / 10000
        lats, lons = [p[0] for p in pts], [p[1] for p in pts]
        row = {"kind": kind, "name": name, "km": round(km, 1), "min": round(float(g.e["weight"][path].sum()) / 60000, 1)}
        for z in zooms:
            row[f"z{z}"] = len(tiles_for(pts, z))
            row[f"z{z}_m1km"] = len(tiles_for(pts, z, 1000))
            x0, y0 = tile_of(max(lats), min(lons), z)
            x1, y1 = tile_of(min(lats), max(lons), z)
            row[f"z{z}_bbox"] = (x1 - x0 + 1) * (y1 - y0 + 1)
        rows.append(row)
        print(row, flush=True)
    Path("data/lb195").mkdir(exist_ok=True, parents=True)
    json.dump(rows, open("data/lb195/trip_tiles.json", "w"), indent=1)


if __name__ == "__main__":
    main()
