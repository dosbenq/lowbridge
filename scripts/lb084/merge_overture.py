"""Merge Overture Maps Places into an OSM search index: search 1.3 (LB-084, #241; docs/interfaces/search.md).

    uv run --with duckdb python -I scripts/lb084/merge_overture.py OVERTURE_NC.parquet UPDATE_TIMES.parquet \
        IN.search.sqlite OUT.search.sqlite [release]

OVERTURE_NC.parquet: Overture places inside North Carolina (results/rq/LB-079-coverage.md, "Reproduce").
UPDATE_TIMES.parquet: id, datasets, update_times (sources[].dataset / sources[].update_time) of the same release.
IN is never written: it is copied to OUT first. OSM wins every duplicate.

Steps (the plan in results/rq/LB-079-coverage.md, numbers in results/rq/LB-084.md):
1. filter: a mapped stop or food category, confidence >= 0.8, operating_status open, a provider besides Overture,
   Overture-signals and BrightQuery (a BrightQuery-only row is a company registration), no company suffix (Inc, LLC) or
   person with credentials ("..., PharmD"), pharmacies only when named like one,
   and a provider updated within 2 years of the release (older rows are often closed or rebranded: Kangaroo Express);
2. dedupe Overture against itself: same category group within 150 m and the same brand wikidata or a similar name;
   the record with brand wikidata, most providers and highest confidence is kept;
3. drop records that match any OSM POI within 150 m (same brand:wikidata or a similar name or brand);
4. chain branches take the name and brand OSM uses for the same brand (by wikidata), so "Tropical Smoothie" sorts
   with the "Tropical Smoothie Cafe" branches by distance instead of beating them on an exact name;
5. add the rest as POIs (osm_type 'o', osm_id from the GERS id), with poi_tag, place_fts, brand_fts and the
   overture_place side table (GERS id, providers, licences); place.source is 'osm' or 'overture'.
"""

import collections
import datetime
import difflib
import math
import os
import re
import shutil
import sqlite3
import sys
import time
import unicodedata

RADIUS_M = 150
FAR_M = 2000
MIN_CONFIDENCE = 0.8
STALE_YEARS = 2
NOT_PROVIDERS = {"Overture", "Overture-signals", "BrightQuery"}
REGISTRY = re.compile(r"\b(inc|llc|l\.l\.c|corp|corporation|enterprises?|holdings|ltd|co\.? inc)\b\.?$", re.I)
PERSON = re.compile(r",\s*(pharmd|md|do|dds|dmd|rph|cpp|np|fnp|pa-c|phd|rn|bcacp|od)\b", re.I)   # "Allison Presnell, PharmD"
PHARMACY_NAME = re.compile(r"pharm|drug|\brx\b|apothec|chemist|cvs|walgreens|rite aid", re.I)
CRYPTO = re.compile(r"bitcoin|coinflip|coin cloud|coinme|rockitcoin|crypto|btm\b", re.I)
POI_RANK = {"amenity": 30, "tourism": 35, "shop": 25}   # as scripts/build_search_index.py

# Overture taxonomy.primary -> OSM tags (amenity, shop, cuisine, tourism). Every value lands in a StopCategories
# category or food word (tests/test_lb084_overture.py). Not taken from Overture (OSM kept): restroom, parking and EV
# charging (Overture has almost none) and hospital (Overture "hospital" is mostly clinics and practices).
FOOD = "restaurant"
CUISINE = {
    "thai_restaurant": "thai", "chinese_restaurant": "chinese", "mexican_restaurant": "mexican", "texmex_restaurant": "tex-mex",
    "taco_restaurant": "tacos", "japanese_restaurant": "japanese", "sushi_restaurant": "sushi", "ramen_restaurant": "ramen",
    "indian_restaurant": "indian", "nepalese_restaurant": "nepalese", "pakistani_restaurant": "pakistani",
    "italian_restaurant": "italian", "pizza_restaurant": "pizza", "barbecue_restaurant": "barbecue", "burger_restaurant": "burger",
    "sandwich_shop": "sandwich", "delicatessen": "deli", "chicken_restaurant": "chicken", "chicken_wings_restaurant": "wings",
    "seafood_restaurant": "seafood", "fish_and_chips_restaurant": "fish_and_chips", "breakfast_and_brunch_restaurant": "breakfast",
    "pancake_house": "pancake", "waffle_restaurant": "waffle", "bagel_shop": "bagel", "steakhouse": "steak_house",
    "vietnamese_restaurant": "vietnamese", "korean_restaurant": "korean", "mediterranean_restaurant": "mediterranean",
    "greek_restaurant": "greek", "lebanese_restaurant": "lebanese", "middle_eastern_restaurant": "middle_eastern",
    "turkish_restaurant": "turkish", "bubble_tea_shop": "bubble_tea", "hot_dog_restaurant": "hot_dog",
    "smoothie_juice_bar": "juice", "juice_bar": "juice", "coffee_shop": "coffee_shop", "cafe": "coffee_shop",
    "american_restaurant": "american", "southern_american_restaurant": "american", "diner": "diner",
}
FOOD_BASIC = {   # basic_category of eating places -> amenity
    "restaurant": "restaurant", "casual_eatery": "restaurant", "fast_food_restaurant": "fast_food", "food_court": "food_court",
    "coffee_shop": "cafe", "cafe": "cafe", "smoothie_juice_bar": "cafe", "bar": "bar",
}
OTHER = {   # taxonomy.primary -> (amenity, shop, cuisine, tourism)
    "bakery": ("", "bakery", "", ""), "cupcake_shop": ("", "bakery", "", ""), "donut_shop": ("fast_food", "", "donut", ""),
    "ice_cream_shop": ("ice_cream", "", "", ""), "frozen_yogurt_shop": ("ice_cream", "", "", ""), "gelato_shop": ("ice_cream", "", "", ""),
    "grocery_store": ("", "supermarket", "", ""), "supermarket": ("", "supermarket", "", ""),
    "organic_grocery_store": ("", "grocery", "", ""), "international_grocery_store": ("", "grocery", "", ""),
    "mexican_grocery_store": ("", "grocery", "", ""), "asian_grocery_store": ("", "grocery", "", ""),
    "convenience_store": ("", "convenience", "", ""),
    "pharmacy": ("pharmacy", "", "", ""), "drugstore": ("pharmacy", "", "", ""), "pharmacy_and_drug_store": ("pharmacy", "", "", ""),
    "gas_station": ("fuel", "", "", ""), "truck_gas_station": ("fuel", "", "", ""),
    "bank": ("bank", "", "", ""), "bank_or_credit_union": ("bank", "", "", ""), "credit_union": ("bank", "", "", ""),
    "atm": ("atm", "", "", ""), "car_wash": ("car_wash", "", "", ""),
    "hotel": ("", "", "", "hotel"), "motel": ("", "", "", "motel"),
}
NOT_FOOD = {"food_truck_stand", "food_truck"}   # positions move


def tags(cat, basic, name=""):
    """(amenity, shop, cuisine, tourism) for an Overture record, or None when it is in no category we take."""
    if cat in NOT_FOOD or basic in NOT_FOOD:
        return None
    if cat in OTHER:
        t = OTHER[cat]
        if t[0] == "atm" and CRYPTO.search(name or ""):
            return None
        if t[0] == "bank" and re.search(r"\batm\b", name or "", re.I):
            return ("atm", "", "", "")
        if t[0] == "pharmacy" and not PHARMACY_NAME.search(name or ""):   # pharmacists, clinics, labs: "Debra W. Kemp"
            return None
        return t
    if basic in FOOD_BASIC or cat in CUISINE:
        amenity = FOOD_BASIC.get(basic) or ("cafe" if cat in ("coffee_shop", "cafe", "smoothie_juice_bar") else FOOD)
        if cat == "pub" or cat == "irish_pub":
            amenity = "pub"
        cuisine = CUISINE.get(cat) or (cat[: -len("_restaurant")] if cat and cat.endswith("_restaurant") else "")
        return (amenity, "", cuisine, "")
    return None


def group(t):
    """Category group for dedupe: a bank and its ATM, or a gas station and its store, are different places."""
    a, s, _, tr = t
    if a in ("restaurant", "fast_food", "food_court", "cafe", "bar", "pub", "ice_cream") or s == "bakery":
        return "food"
    return a or s or tr


GENERIC = {"restaurant", "the", "and", "grill", "cafe", "bar", "kitchen", "co", "company", "llc", "inc", "of"}


def norm(s):
    s = unicodedata.normalize("NFKD", (s or "").casefold()).encode("ascii", "ignore").decode().replace("'", "").replace("’", "")
    s = s.replace("&", " and ")
    return [w for w in re.findall(r"[a-z0-9]+", s) if w not in GENERIC] or re.findall(r"[a-z0-9]+", s)


def similar(a, b):
    """1.0 for the same name (ignoring case, apostrophes, & and generic words) or one a prefix of the other; else difflib."""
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


def same_place(a, b):
    """a, b: dicts with name, brand, wikidata. Same brand wikidata, or a similar name or brand."""
    if a.get("wikidata") and a.get("wikidata") == b.get("wikidata"):
        return True
    na = [x for x in (a["name"], a.get("brand")) if x]
    nb = [x for x in (b["name"], b.get("brand")) if x]
    return max(similar(x, y) for x in na for y in nb) >= 0.75


class Grid:
    """Points in 0.005 degree cells (~550 m), for neighbours within RADIUS_M."""
    def __init__(self, items):
        self.cells = collections.defaultdict(list)
        for it in items:
            self.cells[(round(it["lat"] / 0.005), round(it["lon"] / 0.005))].append(it)

    def near(self, lat, lon, r=RADIUS_M):
        cy, cx = round(lat / 0.005), round(lon / 0.005)
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                for it in self.cells.get((cy + dy, cx + dx), ()):
                    if dist((lat, lon), (it["lat"], it["lon"])) <= r:
                        yield it


def keep(r, release, cutoff):
    """Filter step 1. r: an Overture record dict."""
    if not r["name"] or r["tags"] is None or r["confidence"] < MIN_CONFIDENCE or r["status"] != "open":
        return False
    providers = [d for d in r["datasets"] if d not in NOT_PROVIDERS]
    if not providers or REGISTRY.search(r["name"].strip()) or PERSON.search(r["name"]):
        return False
    fresh = [t for d, t in zip(r["datasets"], r["update_times"]) if d not in NOT_PROVIDERS and t]
    return not cutoff or not fresh or max(fresh)[:10] >= cutoff


def dedupe(rows):
    """Step 2: one record per place. Union of records in the same category group within RADIUS_M that are the same place."""
    parent = list(range(len(rows)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i
    for i, r in enumerate(rows):
        r["_i"] = i
    grid = Grid(rows)
    for r in rows:
        for o in grid.near(r["lat"], r["lon"]):
            if o["_i"] > r["_i"] and group(o["tags"]) == group(r["tags"]) and same_place(r, o):
                parent[find(o["_i"])] = find(r["_i"])
    best = {}
    for r in rows:
        k = find(r["_i"])
        score = (bool(r.get("wikidata")), len(set(r["datasets"]) - NOT_PROVIDERS), r["confidence"], r["id"])
        if k not in best or score > best[k][0]:
            best[k] = (score, r)
    return [r for _, r in sorted(best.values(), key=lambda x: x[1]["_i"])]


FALLBACK_NAMES = {"Gas station", "EV charging station", "Restroom", "ATM", "Parking"}   # unnamed OSM stops (build_search_index)
FALLBACK_M = 75


def unmatched(rows, osm, far_m=FAR_M):
    """Step 3: records with no OSM POI that is the same place (OSM wins): one within RADIUS_M with the same brand wikidata
    or a similar name, an unnamed OSM stop of the same kind within FALLBACK_M, or one within far_m with the very same name when fewer than 3 OSM POIs have that name (a local
    place whose position differs between the sources, "Sho Nuff Seafood" 1.5 km apart; not a chain branch)."""
    grid = Grid(osm)
    by_name = collections.defaultdict(list)
    for o in osm:
        by_name["".join(norm(o["name"]))].append(o)

    def far_twin(r):
        same = by_name.get("".join(norm(r["name"])), [])
        return 0 < len(same) < 3 and any(dist((r["lat"], r["lon"]), (o["lat"], o["lon"])) <= far_m for o in same)
    def twin(r, o):   # an unnamed OSM stop of the same kind within FALLBACK_M ("ATM" for "Wells Fargo ATM") is the same place
        return same_place(r, o) or (o["name"] in FALLBACK_NAMES and o.get("group") == group(r["tags"])
                                    and dist((r["lat"], r["lon"]), (o["lat"], o["lon"])) <= FALLBACK_M)
    return [r for r in rows if not any(twin(r, o) for o in grid.near(r["lat"], r["lon"])) and not far_twin(r)]


def chain_names(osm, min_branches=3):
    """Brand wikidata -> (the name most OSM branches use, the OSM brand, category group), for brands with min_branches+ OSM
    POIs of which at least half share that name."""
    names, brands, groups = (collections.defaultdict(collections.Counter) for _ in range(3))
    for o in osm:
        if o.get("wikidata"):
            names[o["wikidata"]][o["name"]] += 1
            groups[o["wikidata"]][o["group"]] += 1
            if o.get("brand"):
                brands[o["wikidata"]][o["brand"]] += 1
    out = {}
    for w, c in names.items():
        n, k = c.most_common(1)[0]
        if sum(c.values()) >= min_branches and k * 2 >= sum(c.values()):
            out[w] = (n, brands[w].most_common(1)[0][0] if brands[w] else n, groups[w].most_common(1)[0][0])
    return out


def chain_keys(chains):
    """Words of each chain's OSM name and brand -> wikidata; words shared by two chains are left out."""
    keys = collections.defaultdict(set)
    for w, (name, brand, _) in chains.items():
        for x in (name, brand):
            if norm(x):
                keys[tuple(norm(x))].add(w)
    return {k: next(iter(v)) for k, v in keys.items() if len(v) == 1}


def canonical(r, chains, keys=None):
    """Step 4: a chain branch takes OSM's name and brand for that chain ("Tropical Smoothie" -> "Tropical Smoothie Cafe",
    "Food Lion Grocery Store of Oak Island" -> "Food Lion", "Chipotle Mexican Grill" -> "Chipotle"), so branches from both
    sources rank alike. The chain is the record's brand wikidata; without one, a chain whose OSM name or brand words start
    the record's brand or name, in the same category group. A branch with its own name ("Quick Stop", brand Shell) keeps it."""
    w = r.get("wikidata") or ""
    if w not in chains and keys:
        for x in (r.get("brand"), r["name"]):
            t = norm(x)
            hit = [keys[tuple(t[:i])] for i in range(len(t), 0, -1) if tuple(t[:i]) in keys]
            if hit and chains[hit[0]][2] == group(r["tags"]):
                w = hit[0]
                break
    c = chains.get(w)
    if not c:
        return r
    name, brand, _ = c
    n = norm(r["name"])
    starts = any(k and n[:len(k)] == k for k in (norm(r.get("brand")), norm(brand), norm(name)))
    if starts or similar(r["name"], name) >= 0.75 or similar(r["name"], brand) >= 0.75:
        return dict(r, name=name, brand=brand, wikidata=w, original_name=r["name"])
    return dict(r, brand=brand, wikidata=w)


def osm_id(gers):
    """A stable 60-bit id from the GERS id (stable across Overture releases), so `osm` strings ("o...") can be test keys."""
    return int(gers.replace("-", "")[:15], 16)


def words(s):
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFKD", s.casefold()).encode("ascii", "ignore").decode())


def load_osm(db):
    tr = "coalesce(t.tourism, '')" if "tourism" in [c[1] for c in db.execute("PRAGMA table_info(poi_tag)")] else "''"
    rows = db.execute(f"""SELECT p.id, p.name, p.lat_e7, p.lon_e7, coalesce(t.brand, ''), coalesce(t.brand_wikidata, ''),
        coalesce(t.amenity, ''), coalesce(t.shop, ''), {tr} FROM place p LEFT JOIN poi_tag t ON t.id = p.id WHERE p.kind = 3""").fetchall()
    return [{"id": i, "name": n, "lat": la / 1e7, "lon": lo / 1e7, "brand": b, "wikidata": w, "group": group((a, s, "", t))}
            for i, n, la, lo, b, w, a, s, t in rows]


def context_grid(db):
    """0.01 degree cell -> most common context of the index's addresses and POIs there, like build_search_index.fill."""
    grid = collections.defaultdict(collections.Counter)
    for la, lo, c in db.execute("SELECT lat_e7, lon_e7, context FROM place WHERE kind IN (0, 3) AND context != ''"):
        grid[(round(la / 1e5), round(lo / 1e5))][c] += 1

    def ctx(lat, lon, fallback):
        cy, cx = round(lat / 0.01), round(lon / 0.01)
        c = collections.Counter(grid.get((cy, cx), {}))
        if not c:
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    c.update(grid.get((cy + dy, cx + dx), {}))
        return c.most_common(1)[0][0] if c else (fallback or "").title()
    return ctx


def merge_into(db, records, release):
    """Steps 2-5 on an open copy of the index. records: dicts (id, name, brand, wikidata, tags, confidence, status,
    datasets, licenses, update_times, locality, lat, lon) that passed `keep`. Returns counts."""
    deduped = dedupe(records)
    osm = load_osm(db)
    new = unmatched(deduped, osm)
    chains = chain_names(osm)
    keys = chain_keys(chains)
    new = [canonical(r, chains, keys) for r in new]
    ctx = context_grid(db)
    cols = [c[1] for c in db.execute("PRAGMA table_info(place)")]
    if "source" not in cols:
        db.execute("ALTER TABLE place ADD COLUMN source TEXT NOT NULL DEFAULT 'osm'")
    db.execute("""CREATE TABLE IF NOT EXISTS overture_place(id INTEGER PRIMARY KEY, gers_id TEXT NOT NULL, datasets TEXT NOT NULL,
        licenses TEXT NOT NULL, name TEXT NOT NULL)""")
    has_tourism = "tourism" in [c[1] for c in db.execute("PRAGMA table_info(poi_tag)")]
    nid = db.execute("SELECT max(id) FROM place").fetchone()[0] or 0
    seen = set(r[0] for r in db.execute("SELECT osm_id FROM place WHERE osm_type = 'o'"))
    places, poi, fts, brand_fts, side = [], [], [], [], []
    for r in new:
        oid = osm_id(r["id"])
        assert oid not in seen, f"osm_id collision for {r['id']}"
        seen.add(oid)
        nid += 1
        a, s, cu, tr = r["tags"]
        key, val = ("amenity", a) if a else ("shop", s) if s else ("tourism", tr)
        context = ctx(r["lat"], r["lon"], r.get("locality"))
        places.append((nid, 3, r["name"], context, f"{key}={val}", round(r["lat"] * 1e7), round(r["lon"] * 1e7), POI_RANK[key],
                       "o", oid, "overture"))
        poi.append((nid, a, s, cu, r.get("brand") or "", r.get("wikidata") or "") + ((tr,) if has_tourism else ()))
        fts.append((nid, r["name"], context))
        if r.get("brand") and not set(words(r["brand"])) <= set(words(r["name"])):
            brand_fts.append((nid, r["brand"]))
        side.append((nid, r["id"], ";".join(dict.fromkeys(r["datasets"])), ";".join(dict.fromkeys(r["licenses"])),
                     r.get("original_name") or r["name"]))
    db.executemany("INSERT INTO place(id, kind, name, context, detail, lat_e7, lon_e7, rank, osm_type, osm_id, source) "
                   "VALUES(?,?,?,?,?,?,?,?,?,?,?)", places)
    db.executemany(f"INSERT INTO poi_tag VALUES({','.join('?' * len(poi[0]))})" if poi else "SELECT 1", poi)
    db.executemany("INSERT INTO place_fts(rowid, name, context) VALUES(?,?,?)", fts)
    db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", brand_fts)
    db.executemany("INSERT INTO overture_place VALUES(?,?,?,?,?)", side)
    db.executemany("INSERT OR REPLACE INTO meta VALUES(?,?)", [
        ("version_minor", "3"), ("overture_release", release), ("overture_places", str(len(places))),
        ("overture_license", "CDLA-Permissive-2.0; Foursquare records Apache-2.0 (NOTICE); AllThePlaces records CC0-1.0")])
    return {"filtered": len(records), "deduped": len(deduped), "matched_osm": len(deduped) - len(new), "added": len(places),
            "renamed_to_osm_chain_name": sum(1 for r in new if r.get("original_name")),
            "foursquare": sum(1 for r in new if "Foursquare" in r["datasets"]),
            "alltheplaces": sum(1 for r in new if "AllThePlaces" in r["datasets"])}


def load_overture(parquet, update_times):
    import duckdb
    con = duckdb.connect()
    rows = con.sql(f"""SELECT o.id, o.name, o.cat, o.basic_category, o.brand, o.brand_wikidata, o.confidence, o.operating_status,
            o.datasets, o.licenses, u.update_times, o.locality, o.lat, o.lon
        FROM '{parquet}' o LEFT JOIN (SELECT id, update_times FROM '{update_times}') u USING (id)""").fetchall()
    out = []
    for i, n, cat, basic, b, w, conf, st, ds, lic, ut, loc, la, lo in rows:
        out.append({"id": i, "name": (n or "").strip(), "tags": tags(cat, basic, n), "brand": b, "wikidata": w, "confidence": conf or 0,
                    "status": st, "datasets": list(ds or []), "licenses": list(lic or []), "update_times": list(ut or [None] * len(ds or [])),
                    "locality": loc, "lat": la, "lon": lo, "cat": cat})
    return out


def main(parquet, update_times, index, out, release="2026-11-18.0"):
    t0 = time.time()
    assert os.path.abspath(index) != os.path.abspath(out)
    shutil.copyfile(index, out)
    rel = datetime.date.fromisoformat(release[:10])
    cutoff = rel.replace(year=rel.year - STALE_YEARS).isoformat()
    allrows = load_overture(parquet, update_times)
    mapped = [r for r in allrows if r["tags"] is not None]
    records = [r for r in mapped if keep(r, release, cutoff)]
    stale = [r for r in mapped if keep(r, release, "") and not keep(r, release, cutoff)]
    print(f"Overture NC places: {len(allrows)}; in a mapped category: {len(mapped)}; pass the filter: {len(records)} "
          f"(stale, dropped: {len(stale)}); loaded in {time.time() - t0:.0f}s")
    db = sqlite3.connect(out)
    counts = merge_into(db, records, release)
    db.commit()
    db.execute("INSERT INTO place_fts(place_fts) VALUES('optimize')")
    db.execute("INSERT INTO brand_fts(brand_fts) VALUES('optimize')")
    db.commit()
    db.execute("VACUUM")
    db.close()
    by = collections.Counter()
    db = sqlite3.connect(f"file:{out}?mode=ro", uri=True)
    for a, s, tr in db.execute("SELECT t.amenity, t.shop, t.tourism FROM poi_tag t JOIN place p ON p.id = t.id WHERE p.source = 'overture'"):
        by[a or s or tr] += 1
    print(counts)
    print("added by tag:", dict(by.most_common()))
    print(f"out: {os.path.getsize(out) / 1e6:.1f} MB (in: {os.path.getsize(index) / 1e6:.1f} MB); total {time.time() - t0:.0f}s")


if __name__ == "__main__":
    main(*sys.argv[1:])
