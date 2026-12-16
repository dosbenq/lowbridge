"""Overture-only search queries (LB-084, #241): places the merged index has only from Overture, searched by name.

    python3 -I scripts/lb084/make_overture_queries.py data/lb084/north-carolina.search.sqlite \
        app/Search/Tests/LowbridgeSearchTests/overture_queries.json [n]

Draws n (default 60) places with source 'overture' at random (seed 84) from the whole state, and asks for each by its name
from a focus 2 km away in a random direction. Pass (search-bench, RestaurantSearchTests): the place's id ("o" + GERS-derived
id, stable across rebuilds of the same release) in the first 5 results of SearchQuery(text, focus, limit: 6), the app's call.
The answer is the drawn place itself, never search output.
"""

import json
import math
import random
import sqlite3
import sys


def main(index, out, n=60):
    db = sqlite3.connect(f"file:{index}?mode=ro", uri=True)
    rows = db.execute("""SELECT p.name, p.context, p.lat_e7 / 1e7, p.lon_e7 / 1e7, p.osm_id, p.detail FROM place p
        WHERE p.source = 'overture' ORDER BY p.osm_id""").fetchall()
    rnd = random.Random(84)
    foci, queries = {}, []
    for i, (name, ctx, lat, lon, oid, detail) in enumerate(rnd.sample(rows, int(n)), 1):
        b = rnd.uniform(0, 2 * math.pi)
        f = {"lat": round(lat + 2000 * math.cos(b) / 111_320, 5),
             "lon": round(lon + 2000 * math.sin(b) / (111_320 * math.cos(math.radians(lat))), 5)}
        foci[f"q{i}"] = f
        queries.append({"text": name, "focus": f"q{i}", "osm": [f"o{oid}"], "expect": f"{name}, {ctx} ({detail}, 2.0 km)",
                        "category": False})
    json.dump({"note": "LB-084 (#241). Written by scripts/lb084/make_overture_queries.py from the merged NC index (search 1.3): "
               "places only Overture has, by name, from 2 km away. Pass: the place in the first 5 results of "
               "SearchQuery(text, focus, limit: 6).", "foci": foci, "top": 5, "limit": 6, "queries": queries},
              open(out, "w"), indent=1, ensure_ascii=False)
    print(f"{len(queries)} queries from {len(rows)} Overture places")


if __name__ == "__main__":
    main(*sys.argv[1:])
