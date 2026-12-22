"""NAV-3: US-wide car trips for measuring arrival times, split by place into a tuning and a held-out set. Seeded; the files are committed.

Endpoints are nodes of the published US graph cells (data/ww20/cells) on open primary to residential roads. Metros in the two sets are different
cities, so a held-out result says nothing about a city that was looked at while the model was chosen.

  uv run python scripts/nav3/make_trips.py            # writes tests/rq/us_tune.json and tests/rq/us_heldout.json
"""
import json
import math
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/ww"))
import cells_v1  # noqa: E402

CELLS = ROOT / "data/ww20/cells"
# name: (lat, lon of the centre, UTC offset in winter, IANA zone)
E_, C_, M_, P_ = "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles"
TUNE = {"Atlanta": (33.755, -84.39, E_), "Chicago": (41.88, -87.65, C_), "Dallas": (32.79, -96.80, C_), "Los Angeles": (34.05, -118.25, P_),
        "Boston": (42.36, -71.07, E_), "Denver": (39.74, -104.98, M_), "Seattle": (47.61, -122.32, P_), "Tampa": (27.96, -82.46, E_),
        "Columbus": (39.96, -83.00, E_), "Salt Lake City": (40.74, -111.89, M_)}
HELD = {"New York": (40.74, -73.95, E_), "Phoenix": (33.45, -112.07, "America/Phoenix"), "Houston": (29.76, -95.37, C_), "Philadelphia": (39.96, -75.17, E_),
        "Minneapolis": (44.97, -93.26, C_), "Miami": (25.80, -80.22, E_), "San Francisco": (37.70, -122.30, P_), "Nashville": (36.16, -86.78, C_),
        "St. Louis": (38.63, -90.25, C_), "Durham-Raleigh": (35.93, -78.85, E_)}
# Small towns and country: centre points away from the metros above; long trips run between places of the same list.
RURAL_TUNE = {"Asheville": (35.6, -82.55, E_), "Peoria": (40.69, -89.59, C_), "Amarillo": (35.2, -101.83, C_), "Roanoke": (37.27, -79.94, E_),
              "Flagstaff": (35.2, -111.65, "America/Phoenix"), "Bangor": (44.8, -68.77, E_), "Billings": (45.78, -108.5, M_), "Macon": (32.84, -83.63, E_),
              "Redding": (40.59, -122.39, P_), "Wichita": (37.69, -97.34, C_), "Duluth": (46.79, -92.1, C_), "Jackson MS": (32.3, -90.18, C_)}
RURAL_HELD = {"State College": (40.79, -77.86, E_), "Fargo": (46.88, -96.79, C_), "Eugene": (44.05, -123.09, P_), "Bakersfield": (35.37, -119.02, P_),
              "Knoxville": (35.96, -83.92, E_), "Lubbock": (33.58, -101.86, C_), "Burlington": (44.48, -73.21, E_), "Grand Junction": (39.06, -108.55, M_),
              "Lafayette": (30.22, -92.02, C_), "Springfield MO": (37.21, -93.29, C_), "Charleston WV": (38.35, -81.63, E_), "Sioux Falls": (43.55, -96.73, C_)}
store = cells_v1.CellStore(CELLS)
_nodes = {}


def good_nodes(x, y):
    """lat, lon of the junction-to-junction nodes of a local cell whose out-edges are all open primary..residential roads."""
    if (x, y) not in _nodes:
        if not store.exists("local", x, y):
            _nodes[(x, y)] = np.zeros((0, 2))
        else:
            c = store.get("local", x, y)
            a = c.a
            deg = np.diff(c.first.astype(np.int64))
            src = np.repeat(np.arange(len(deg)), deg)
            access = a["attrs"].view("<u2").reshape(len(a["attrs"]), -1)[:, 6]
            ok = (c.rc >= 2) & (c.rc <= 6) & ((a["e_flags"] & 16) == 0) & (access[a["e_attr"]] == 0)
            bad = np.zeros(len(deg), np.int64)
            np.add.at(bad, src, (~ok).astype(np.int64))
            _nodes[(x, y)] = c.latlon[(deg >= 2) & (bad == 0)] / 1e7
            store.cache.clear()
    return _nodes[(x, y)]


def tile(lat, lon, z=10):
    n = 1 << z
    return int((lon + 180) / 360 * n), int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)


def km(a, b):
    return math.hypot((a[0] - b[0]) * 110.574, (a[1] - b[1]) * 111.32 * math.cos(math.radians((a[0] + b[0]) / 2)))


def near(rng, p, lo, hi, tries=60):
    """A road node lo to hi km from p in a random direction, or None (water, no roads)."""
    for _ in range(tries):
        d, th = rng.uniform(lo, hi), rng.uniform(0, 2 * math.pi)
        q = (p[0] + d * math.cos(th) / 110.574, p[1] + d * math.sin(th) / (111.32 * math.cos(math.radians(p[0]))))
        nd = good_nodes(*tile(*q))
        if len(nd):
            k = np.hypot((nd[:, 0] - q[0]) * 110.574, (nd[:, 1] - q[1]) * 111.32 * math.cos(math.radians(q[0])))
            j = int(k.argmin())
            if k[j] < 1.5:
                return float(nd[j, 0]), float(nd[j, 1])
    return None


def build(metros, rural, seed, prefix):
    rng, trips = np.random.default_rng(seed), []

    def add(stratum, place, tz, a, b):
        if a and b:
            trips.append({"id": f"{prefix}{len(trips) + 1:03d}", "stratum": stratum, "place": place, "tz": tz, "mode": "car",
                          "origin": {"lat": round(a[0], 6), "lon": round(a[1], 6)}, "destination": {"lat": round(b[0], 6), "lon": round(b[1], 6)},
                          "straight_km": round(km(a, b), 1)})
    for name, (la, lo, tz) in metros.items():
        for n, reach, lo_km, hi_km, st in ((8, 14, 1.5, 7, "metro_short"), (8, 25, 8, 20, "metro_medium"), (6, 25, 25, 55, "metro_long")):
            for _ in range(n):
                a = near(rng, (la, lo), 0, reach)
                add(st, name, tz, a, a and near(rng, a, lo_km, hi_km))
    places = list(rural.items())
    for name, (la, lo, tz) in places:
        for n, lo_km, hi_km, st in ((2, 2, 8, "town_short"), (3, 15, 60, "rural")):
            for _ in range(n):
                a = near(rng, (la, lo), 0, 6 if st == "town_short" else 40)
                add(st, name, tz, a, a and near(rng, a, lo_km, hi_km))
    for name, (la, lo, tz) in places + list(metros.items()):
        for lo_km, hi_km in ((100, 220), (220, 480)):
            a = near(rng, (la, lo), 0, 20)
            add("highway", name, tz, a, a and near(rng, a, lo_km, hi_km))
    return {"seed": seed, "source": "nodes of the us-20261215-v1 graph cells (OpenStreetMap, ODbL); scripts/nav3/make_trips.py", "trips": trips}


if __name__ == "__main__":
    for name, metros, rural, seed, prefix in (("us_tune", TUNE, RURAL_TUNE, 31, "u"), ("us_heldout", HELD, RURAL_HELD, 32, "h")):
        doc = build(metros, rural, seed, prefix)
        (ROOT / f"tests/rq/{name}.json").write_text(json.dumps(doc, indent=0) + "\n")
        n = {}
        for t in doc["trips"]:
            n[t["stratum"]] = n.get(t["stratum"], 0) + 1
        print(name, len(doc["trips"]), n)
