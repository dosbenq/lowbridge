"""Write the trip solver's CI place list (LB-064) from the NC search index.

    uv run python -I scripts/m7/lb-064/make_fixture_places.py data/m8/north-carolina.search.sqlite \
        app/TripPlanner/Tests/LowbridgeTripPlannerTests/Fixtures/durham_places.json

The committed Durham graph (tests/regression/durham.graph) covers -79.00,35.94,-78.84,36.06. The solver tests build a small search
index from this list at test time, so CI needs neither the 200 MB index nor the 280 MB graph. Kept from the bbox: every POI of a stop
category used by the fixtures (fuel, coffee, pharmacy, food, convenience, restroom, bank, ATM, car wash), named landmarks, towns and
neighbourhoods of rank >= 50, plus the brands the cases name. The Streets at Southpoint and its neighbours lie about 4 km south of the
bbox; they are moved 5.0 km north (+0.045 degrees latitude, layout kept) and marked "relocated": stand-ins, not real positions.
Standard library only; output is sorted, so a rebuild of the same index gives the same file.
"""

import json
import sqlite3
import sys

BBOX = (-79.00, 35.94, -78.84, 36.06)
AMENITIES = {"fuel", "cafe", "pharmacy", "restaurant", "fast_food", "toilets", "bank", "atm", "car_wash", "ice_cream"}
SHOPS = {"convenience", "chemist", "coffee", "supermarket"}
BRANDS = ("Starbucks", "Bojangles", "Walgreens", "Sheetz", "Costco", "Shell", "Target", "Dunkin")
LANDMARKS = ("Duke Chapel", "Sarah P. Duke Gardens", "Durham Performing Arts Center", "Durham Bulls Athletic Park", "Carolina Theatre",
             "Duke University Hospital")
SOUTHPOINT = ("The Streets at Southpoint", "Porsche Southpoint", "Jordan at Southpoint", "AMC Southpoint 17", "Southpoint Pharmacy",
              "The Hills at Southpoint")
SHIFT = 0.045


def rows(db, where, args=()):
    q = """SELECT p.id, p.kind, p.name, p.context, p.detail, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id,
                  t.amenity, t.shop, t.cuisine, t.brand, t.brand_wikidata, t.tourism
           FROM place p LEFT JOIN poi_tag t ON t.id = p.id WHERE """ + where
    return db.execute(q, args).fetchall()


def main(src, dst):
    db = sqlite3.connect(f"file:{src}?mode=ro", uri=True)
    lo_lon, lo_lat, hi_lon, hi_lat = (int(v * 1e7) for v in BBOX)
    inbox = f"p.lat_e7 BETWEEN {lo_lat} AND {hi_lat} AND p.lon_e7 BETWEEN {lo_lon} AND {hi_lon}"
    am = ",".join(f"'{a}'" for a in AMENITIES)
    sh = ",".join(f"'{s}'" for s in SHOPS)
    picked = {}
    for r in rows(db, f"{inbox} AND p.kind = 3 AND (t.amenity IN ({am}) OR t.shop IN ({sh}))"):
        picked[r[0]] = (r, False)
    for b in BRANDS:
        for r in rows(db, f"{inbox} AND p.kind = 3 AND (p.name LIKE ? OR t.brand LIKE ?)", (b + "%", b + "%")):
            picked[r[0]] = (r, False)
    for n in LANDMARKS:
        for r in rows(db, f"{inbox} AND p.kind = 3 AND p.name = ?", (n,)):
            picked[r[0]] = (r, False)
    for r in rows(db, f"{inbox} AND p.kind = 2 AND p.rank >= 50"):
        picked[r[0]] = (r, False)
    for n in SOUTHPOINT:
        for r in rows(db, "p.kind IN (2, 3) AND p.name = ? AND p.lat_e7 BETWEEN 358500000 AND 359400000", (n,)):
            picked[r[0]] = (r, True)
    out = []
    for pid in sorted(picked):
        r, moved = picked[pid]
        (_, kind, name, context, detail, lat, lon, rank, ot, oid, amenity, shop, cuisine, brand, bw, tourism) = r
        out.append({k: v for k, v in {
            "id": pid, "kind": kind, "name": name, "context": context, "detail": detail,
            "lat": round(lat / 1e7 + (SHIFT if moved else 0), 7), "lon": round(lon / 1e7, 7), "rank": rank, "osm": f"{ot}{oid}",
            "amenity": amenity or "", "shop": shop or "", "cuisine": cuisine or "", "brand": brand or "",
            "brand_wikidata": bw or "", "tourism": tourism or "", **({"relocated": True} if moved else {}),
        }.items() if v != ""})  # empty tags omitted
    with open(dst, "w") as f:
        f.write('{"source": "lowbridge search index v1.2 (data/m8), OpenStreetMap contributors, ODbL", "bbox": %s, "places": [\n'
                % json.dumps(list(BBOX)))
        f.write(",\n".join(json.dumps(p, ensure_ascii=False, sort_keys=True) for p in out))
        f.write("\n]}\n")
    print(f"{len(out)} places ({sum(1 for p in out if p.get('relocated'))} relocated) -> {dst}")


if __name__ == "__main__":
    main(*sys.argv[1:3])
