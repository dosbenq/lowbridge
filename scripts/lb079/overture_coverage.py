"""OSM POI coverage vs Overture Maps Places, and a prototype merge for Durham (LB-079 follow-up, LB-084).

    uv run --with duckdb python -I scripts/lb079/overture_coverage.py stats  OVERTURE_NC.parquet INDEX.search.sqlite
    uv run --with duckdb python -I scripts/lb079/overture_coverage.py merge  OVERTURE_NC.parquet INDEX.search.sqlite OUT.search.sqlite OUT_QUERIES.json

OVERTURE_NC.parquet: Overture places (release 2026-11-18.0) inside North Carolina, written by the DuckDB query in
results/rq/LB-079-coverage.md (columns id, name, cat, hier, cat_alt, basic_category, brand, brand_wikidata, confidence,
operating_status, datasets, licenses, region, locality, lon, lat). Data stays under data/lb079/ and is never committed.

stats: NC counts, licences, category mapping to the stop categories, and Durham coverage: how many Overture food places have
an OSM match (same brand:wikidata, or a similar name, within 150 m), for all of them, for the likely-real ones (confidence
>= 0.9, not closed, from 2+ providers) and for AllThePlaces chain locations (brand store locators, CC0) as ground truth.
merge: copies INDEX to OUT and adds the Durham Overture food places that have no OSM match (confidence >= 0.8, not closed)
as POIs (osm_type 'o'), then writes a query list of 40 of them by name (expected: any result within 250 m of the place).
"""

import difflib
import json
import math
import random
import re
import shutil
import sqlite3
import sys
import unicodedata

import duckdb

DURHAM = (35.90, 36.08, -79.00, -78.80)   # lat min/max, lon min/max: the city and its edges
FOCUS = (35.9940, -78.8986)               # downtown Durham, CCB Plaza (as in restaurant_queries.json)
OSM_FOOD = ("restaurant", "fast_food", "cafe", "ice_cream", "food_court", "bar", "pub")
OV_FOOD = ("restaurant", "casual_eatery", "fast_food_restaurant", "bar", "coffee_shop", "cafe", "smoothie_juice_bar",
           "food_truck_stand", "food_court")
# Overture taxonomy / basic_category -> stop category (StopCategories.all). Matched on taxonomy.primary or basic_category.
STOP = {
    "fuel": ["gas_station"], "ev_charging": ["ev_charging_station"], "coffee": ["coffee_shop", "cafe"],
    "pharmacy": ["pharmacy", "drugstore", "pharmacy_and_drug_store"],
    "restaurant": ["restaurant", "casual_eatery", "fast_food_restaurant", "food_court"], "fast_food": ["fast_food_restaurant"],
    "pizza": ["pizza_restaurant"], "bakery": ["bakery", "donut_shop"], "ice_cream": ["ice_cream_shop", "frozen_yogurt_shop"],
    "grocery": ["grocery_store", "supermarket"], "convenience": ["convenience_store"], "restroom": ["public_toilet", "restroom"],
    "bank": ["bank", "bank_or_credit_union"], "hospital": ["hospital"], "car_wash": ["car_wash"], "atm": ["atm"],
    "parking": ["parking", "parking_lot"], "hotel": ["hotel", "motel"],
}
OSM_STOP = {  # the same categories in the index's poi_tag (StopCategories rules, without cuisine)
    "fuel": "amenity='fuel'", "ev_charging": "amenity='charging_station'", "coffee": "amenity='cafe' OR shop='coffee'",
    "pharmacy": "amenity='pharmacy' OR shop='chemist'", "restaurant": "amenity IN ('restaurant','fast_food','food_court')",
    "fast_food": "amenity='fast_food'", "pizza": "cuisine LIKE '%pizza%' AND amenity IN ('restaurant','fast_food')",
    "bakery": "shop='bakery'", "ice_cream": "amenity='ice_cream' OR shop='ice_cream'",
    "grocery": "shop IN ('supermarket','grocery','greengrocer')", "convenience": "shop='convenience'",
    "restroom": "amenity='toilets'", "bank": "amenity='bank'", "hospital": "amenity='hospital'", "car_wash": "amenity='car_wash'",
    "atm": "amenity='atm'", "parking": "amenity='parking'", "hotel": "tourism IN ('hotel','motel','guest_house')",
}
GENERIC = {"restaurant", "the", "and", "grill", "cafe", "bar", "kitchen", "co", "company", "llc", "inc", "of"}


def norm(s):
    s = unicodedata.normalize("NFKD", (s or "").casefold()).encode("ascii", "ignore").decode().replace("'", "").replace("&", " and ")
    return [w for w in re.findall(r"[a-z0-9]+", s) if w not in GENERIC] or re.findall(r"[a-z0-9]+", s)


def similar(a, b):
    na, nb = norm(a), norm(b)
    if not na or not nb:
        return 0.0
    ja, jb = "".join(na), "".join(nb)
    if ja == jb or (min(len(ja), len(jb)) >= 4 and (ja.startswith(jb) or jb.startswith(ja))):
        return 1.0
    return difflib.SequenceMatcher(None, " ".join(sorted(na)), " ".join(sorted(nb))).ratio()


def dist(a, b):
    p = math.pi / 180
    h = math.sin((b[0] - a[0]) * p / 2) ** 2 + math.cos(a[0] * p) * math.cos(b[0] * p) * math.sin((b[1] - a[1]) * p / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


def overture(con, where):
    return con.sql(f"SELECT id, name, cat, basic_category, brand, brand_wikidata, confidence, operating_status, datasets, "
                   f"locality, lat, lon FROM ov WHERE {where}").fetchall()


def osm_pois(db, box, cond):
    return db.execute(f"""SELECT p.id, p.name, p.lat_e7 / 1e7, p.lon_e7 / 1e7, t.brand, t.brand_wikidata, t.amenity, t.cuisine
        FROM poi_tag t JOIN place p ON p.id = t.id WHERE ({cond}) AND p.lat_e7 BETWEEN ? AND ? AND p.lon_e7 BETWEEN ? AND ?""",
                      [round(box[0] * 1e7), round(box[1] * 1e7), round(box[2] * 1e7), round(box[3] * 1e7)]).fetchall()


def matcher(osm, radius=150):
    grid = {}
    for o in osm:
        grid.setdefault((round(o[2] / 0.005), round(o[3] / 0.005)), []).append(o)

    def match(name, wikidata, lat, lon, r=radius, brand=None):
        cy, cx = round(lat / 0.005), round(lon / 0.005)
        best = None
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                for o in grid.get((cy + dy, cx + dx), []):
                    d = dist((lat, lon), (o[2], o[3]))
                    if d > r:
                        continue
                    names = [n for n in (name, brand) if n]
                    s = 1.0 if wikidata and wikidata == o[5] else max(
                        [similar(n, o[1]) for n in names] + [similar(n, o[4]) for n in names if o[4]] + [0])
                    if s >= 0.75 and (best is None or (s, -d) > best[0]):
                        best = ((s, -d), o)
        return best[1] if best else None
    return match


def connect(parquet):
    con = duckdb.connect()
    con.sql(f"CREATE VIEW ov AS SELECT * FROM '{parquet}'")
    return con


def pct(a, b):
    return f"{a}/{b} ({100 * a / max(b, 1):.0f}%)"


def stats(parquet, index):
    con, db = connect(parquet), sqlite3.connect(f"file:{index}?mode=ro", uri=True)
    q = lambda s: con.sql(s).fetchall()
    print("## North Carolina")
    print("Overture places:", q("SELECT count(*) FROM ov")[0][0], "| OSM POIs in the index:",
          db.execute("SELECT count(*) FROM place WHERE kind = 3").fetchone()[0])
    print("operating_status:", q("SELECT operating_status, count(*) FROM ov GROUP BY 1 ORDER BY 2 DESC"))
    print("records per provider:", q("SELECT d, count(*) FROM (SELECT unnest(datasets) d FROM ov) GROUP BY 1 ORDER BY 2 DESC"))
    print("records per licence:", q("SELECT l, count(DISTINCT id) FROM (SELECT id, unnest(licenses) l FROM ov) GROUP BY 1 ORDER BY 2 DESC"))
    print("confidence p10/p25/p50/p75/p90:", [round(x, 2) for x in q("SELECT quantile_cont(confidence, [.1,.25,.5,.75,.9]) FROM ov")[0][0]])
    print("\n| category | Overture NC (conf >= 0.8, not closed) | OSM index NC |\n|---|---|---|")
    for c, vals in STOP.items():
        v = ",".join(f"'{x}'" for x in vals)
        n = q(f"SELECT count(*) FROM ov WHERE (cat IN ({v}) OR basic_category IN ({v})) AND confidence >= 0.8 "
              "AND coalesce(operating_status, 'open') = 'open'")[0][0]
        m = db.execute(f"SELECT count(*) FROM poi_tag WHERE {OSM_STOP[c]}").fetchone()[0]
        print(f"| {c} | {n} | {m} |")
    # Durham food
    lat0, lat1, lon0, lon1 = DURHAM
    box = f"lat BETWEEN {lat0} AND {lat1} AND lon BETWEEN {lon0} AND {lon1}"
    food = ",".join(f"'{x}'" for x in OV_FOOD)
    ov = overture(con, f"{box} AND basic_category IN ({food})")
    osm = osm_pois(db, (lat0, lat1, lon0, lon1), "amenity IN (" + ",".join(f"'{x}'" for x in OSM_FOOD) + ")")
    match = matcher(osm)
    print(f"\n## Durham food places (box {DURHAM})\nOSM food POIs: {len(osm)} | Overture food places: {len(ov)}")
    groups = {
        "all Overture food places": ov,
        "not closed, confidence >= 0.8": [r for r in ov if r[6] >= 0.8 and r[7] != "permanently_closed"],
        "likely real: confidence >= 0.9, open, 1+ provider besides Overture": [
            r for r in ov if r[6] >= 0.9 and r[7] == "open" and any(not d.startswith("Overture") for d in r[8])],
        "AllThePlaces chain locations (brand store locators)": [r for r in ov if "AllThePlaces" in r[8] and r[7] != "permanently_closed"],
    }
    anym = matcher(osm_pois(db, (lat0, lat1, lon0, lon1), "1"))   # against every OSM POI, not only food tags
    print("\n| Overture group | OSM food POI within 150 m | any OSM POI within 150 m |\n|---|---|---|")
    for k, rows in groups.items():
        print(f"| {k} | {pct(sum(1 for r in rows if match(r[1], r[5], r[10], r[11], brand=r[4])), len(rows))} | "
              f"{pct(sum(1 for r in rows if anym(r[1], r[5], r[10], r[11], brand=r[4])), len(rows))} |")
    # the other way: OSM food POIs that Overture lacks (closed or unknown places in OSM)
    om = matcher([(r[0], r[1], r[10], r[11], r[4], r[5]) for r in ov if r[7] != "permanently_closed"])
    print("OSM food POIs with an Overture match within 150 m:", pct(sum(1 for o in osm if om(o[1], o[5], o[2], o[3], brand=o[4])), len(osm)))
    # ground truth for chains: AllThePlaces (brand store locators) in the Triangle, every stop category, against every OSM POI
    tri = (35.60, 36.20, -79.20, -78.45)
    cats = ",".join(f"'{x}'" for c, v in STOP.items() if c not in ("ev_charging", "atm") for x in v)   # Blink and bank ATMs would dominate
    atp = overture(con, f"lat BETWEEN {tri[0]} AND {tri[1]} AND lon BETWEEN {tri[2]} AND {tri[3]} AND list_contains(datasets, 'AllThePlaces') "
                        f"AND (cat IN ({cats}) OR basic_category IN ({cats})) AND coalesce(operating_status, 'open') != 'permanently_closed'")
    allm = matcher(osm_pois(db, tri, "1"))
    hit = [r for r in atp if allm(r[1], r[5], r[10], r[11], brand=r[4])]
    print(f"\nAllThePlaces chain locations in the Triangle {tri} (stop categories but EV charging and ATMs): in OSM within 150 m {pct(len(hit), len(atp))}")
    for c, vals in STOP.items():
        rows = [r for r in atp if r[2] in vals or r[3] in vals]
        if rows:
            print(f"  {c}: {pct(sum(1 for r in rows if r in hit), len(rows))}")
    by = {}
    for r in atp:
        by.setdefault(r[4] or r[1], [0, 0])[1] += 1
    for r in hit:
        by[r[4] or r[1]][0] += 1
    print("| brand | in OSM / store locator |\n|---|---|")
    for b, (h, n) in sorted(by.items(), key=lambda x: -x[1][1])[:25]:
        print(f"| {b} | {h}/{n} |")
    random.seed(79)
    likely = groups["likely real: confidence >= 0.9, open, 1+ provider besides Overture"]
    missing = [r for r in likely if not match(r[1], r[5], r[10], r[11], brand=r[4])]
    print("\nsample of likely-real Overture food places with no OSM match:")
    for r in random.sample(missing, min(20, len(missing))):
        print(f"- {r[1]} ({r[2]}, {r[9]}), confidence {r[6]:.2f}, providers {sorted(set(r[8]))}")


def merge(parquet, index, out, queries_out):
    con = connect(parquet)
    shutil.copyfile(index, out)
    db = sqlite3.connect(out)
    lat0, lat1, lon0, lon1 = DURHAM
    food = ",".join(f"'{x}'" for x in OV_FOOD)
    ov = overture(con, f"lat BETWEEN {lat0} AND {lat1} AND lon BETWEEN {lon0} AND {lon1} AND basic_category IN ({food}) "
                       "AND confidence >= 0.8 AND coalesce(operating_status, 'open') = 'open' AND name IS NOT NULL")
    osm = osm_pois(db, DURHAM, "amenity IN (" + ",".join(f"'{x}'" for x in OSM_FOOD) + ")")
    match = matcher(osm)
    # business-registry rows ("Snguyen Enterprise Inc": BrightQuery is the only provider, or a company suffix) are not storefronts
    registry = re.compile(r"\b(inc|llc|corp|corporation|enterprises?|holdings|ltd)\b\.?$", re.I)
    ov = [r for r in ov if not registry.search(r[1].strip()) and any(d not in ("Overture", "Overture-signals", "BrightQuery") for d in r[8])]
    new = [r for r in ov if not match(r[1], r[5], r[10], r[11], brand=r[4])]
    amenity = {"fast_food_restaurant": "fast_food", "coffee_shop": "cafe", "cafe": "cafe", "bar": "bar", "food_court": "food_court"}
    cuisine = lambda cat: (cat or "").replace("_restaurant", "").replace("_shop", "").replace("barbecue", "barbecue")
    nid = db.execute("SELECT max(id) FROM place").fetchone()[0]
    rows, tags = [], []
    for i, r in enumerate(new, 1):
        pid = nid + i
        rows.append((pid, 3, r[1], r[9] or "", "amenity=" + amenity.get(r[3], "restaurant"), round(r[10] * 1e7), round(r[11] * 1e7), 30, "o", i))
        tags.append((pid, amenity.get(r[3], "restaurant"), "", cuisine(r[2]), r[4] or "", r[5] or "", ""))
    db.executemany("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?)", rows)
    db.executemany("INSERT INTO poi_tag VALUES(?,?,?,?,?,?,?)", tags)
    db.executemany("INSERT INTO place_fts(rowid, name, context) VALUES(?,?,?)", [(r[0], r[2], r[3]) for r in rows])
    db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)",
                   [(t[0], t[4]) for t, r in zip(tags, rows) if t[4] and not set(norm(t[4])) <= set(norm(r[2]))])
    db.execute("INSERT INTO meta VALUES('lb079_prototype', 'Overture places 2026-11-18.0 merged for Durham; not for shipping')")
    db.commit()
    db.close()
    print(f"Overture Durham food places (conf >= 0.8, open, not registry-only): {len(ov)}; matched to OSM: {len(ov) - len(new)}; added: {len(new)}")
    random.seed(84)
    pick = random.sample(new, min(40, len(new)))
    qs = [{"text": r[1], "lat": r[10], "lon": r[11], "id": r[0]} for r in pick]
    json.dump({"focus": {"lat": FOCUS[0], "lon": FOCUS[1]}, "queries": qs}, open(queries_out, "w"), indent=1)


if __name__ == "__main__":
    {"stats": stats, "merge": merge}[sys.argv[1]](*sys.argv[2:])
