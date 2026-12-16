"""LB-084 (#241): Overture Maps Places merged into the search index (scripts/lb084/merge_overture.py, search 1.3)."""

import importlib.util
import re
import sqlite3
from pathlib import Path

ROOT = Path(__file__).parent.parent
spec = importlib.util.spec_from_file_location("merge_overture", ROOT / "scripts/lb084/merge_overture.py")
mo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mo)
SWIFT = (ROOT / "app/Search/Sources/LowbridgeSearch/StopCategories.swift").read_text()


def swift_list(key):
    out = set()
    for m in re.finditer(key + r": \[([^\]]*)\]", SWIFT):
        out |= set(re.findall(r'"([^"]+)"', m.group(1)))
    return out


AMENITIES, SHOPS, CUISINES, TOURISMS = swift_list("amenity"), swift_list("shop"), swift_list("cuisine"), swift_list("tourism")
CUISINE_AMENITIES = set(re.search(r"cuisineAmenities = \[([^\]]*)\]", SWIFT).group(1).replace('"', "").replace(" ", "").split(","))


def test_every_mapped_tag_lands_in_a_category():
    for cat, (a, s, cu, t) in mo.OTHER.items():
        assert (a in AMENITIES or s in SHOPS or t in TOURISMS or (a in CUISINE_AMENITIES and cu in CUISINES)), cat
    for amenity in mo.FOOD_BASIC.values():
        assert amenity in AMENITIES | CUISINE_AMENITIES
    # cuisine values with no food word of their own are still restaurants (found by name and by "restaurant")
    no_word = {"american", "diner"}
    for cat, cu in mo.CUISINE.items():
        assert cu in CUISINES or cu in no_word, (cat, cu)


def test_osm_only_categories_and_exclusions():
    for cat in ("ev_charging_station", "parking", "parking_lot", "public_toilet", "restroom", "hospital", "food_truck_stand"):
        assert mo.tags(cat, cat) is None, cat
    assert mo.tags("atm", "atm", "Bitcoin Depot - Bitcoin ATM") is None
    assert mo.tags("bank_or_credit_union", "bank_or_credit_union", "Bank of America ATM") == ("atm", "", "", "")
    assert mo.tags("pharmacy", "pharmacy_and_drug_store", "Debra W. Kemp") is None
    assert mo.tags("pharmacy", "pharmacy_and_drug_store", "Gurley's Pharmacy") == ("pharmacy", "", "", "")
    assert mo.tags("thai_restaurant", "restaurant") == ("restaurant", "", "thai", "")
    assert mo.tags("steakhouse", "restaurant")[2] == "steak_house"
    assert mo.tags("coffee_shop", "coffee_shop") == ("cafe", "", "coffee_shop", "")
    assert mo.tags("cuban_restaurant", "restaurant") == ("restaurant", "", "cuban", "")


def rec(name, lat, lon, cat="restaurant", basic="restaurant", **kw):
    r = {"id": kw.pop("id", f"{name}-{lat}-{lon}"), "name": name, "tags": mo.tags(cat, basic, name), "brand": None, "wikidata": None,
         "confidence": 0.95, "status": "open", "datasets": ["meta", "Overture"], "licenses": ["CDLA-Permissive-2.0"] * 2,
         "update_times": ["2026-11-01", "2026-11-02"], "locality": "Durham", "lat": lat, "lon": lon}
    r.update(kw)
    return r


def test_filter():
    cutoff = "2024-11-18"
    assert mo.keep(rec("Koumi", 36.0, -78.9), "", cutoff)
    assert not mo.keep(rec("Koumi", 36.0, -78.9, confidence=0.7), "", cutoff)
    assert not mo.keep(rec("Koumi", 36.0, -78.9, status="permanently_closed"), "", cutoff)
    assert not mo.keep(rec("Koumi", 36.0, -78.9, status=None), "", cutoff)
    assert not mo.keep(rec("Koumi", 36.0, -78.9, datasets=["BrightQuery", "Overture"]), "", cutoff)   # registry only
    assert not mo.keep(rec("Snguyen Enterprise Inc", 36.0, -78.9), "", cutoff)
    assert not mo.keep(rec("Allison Presnell, PharmD", 36.0, -78.9, "pharmacy", "pharmacy"), "", cutoff)
    assert not mo.keep(rec("Kangaroo Express", 36.0, -78.9, datasets=["Microsoft", "Overture"],
                           update_times=["2015-05-12", "2026-11-02"]), "", cutoff)                   # stale
    assert mo.keep(rec("Koumi", 36.0, -78.9, datasets=["Foursquare", "Overture"], update_times=["2025-04-23", "2026-11-11"]), "", cutoff)


def test_dedupe_keeps_one_record_per_place():
    a = rec("Food Lion Grocery Store of Oak Island", 33.9113, -78.1041, "grocery_store", "food_and_beverage_store",
            wikidata="Q1435950", datasets=["AllThePlaces", "Overture"])
    b = rec("Food Lion", 33.91131, -78.10411, "grocery_store", "food_and_beverage_store")
    bank = rec("Truist", 35.0, -79.0, "bank_or_credit_union", "bank_or_credit_union")
    atm = rec("Truist", 35.0, -79.0, "atm", "atm")
    out = mo.dedupe([a, b, bank, atm])
    assert [r["name"] for r in out] == ["Food Lion Grocery Store of Oak Island", "Truist", "Truist"]   # the one with wikidata wins


def test_osm_wins():
    osm = [{"id": 1, "name": "Sho Nuff Seafood", "lat": 36.000, "lon": -78.900, "brand": "", "wikidata": "", "group": "food"}]
    osm += [{"id": 10 + i, "name": "Starbucks", "lat": 35.0 + i, "lon": -78.0, "brand": "Starbucks", "wikidata": "Q37158", "group": "food"}
            for i in range(3)]
    near = rec("Sho Nuff Seafood Restaurant", 36.0005, -78.9005)    # 70 m: same place
    far = rec("Sho Nuff Seafood", 36.0135, -78.900)                 # 1.5 km, a local name: same place, other position
    chain = rec("Starbucks", 35.01, -78.0, wikidata="Q37158")       # 1.1 km from a branch: another branch
    other = rec("Koumi", 36.0005, -78.9005)
    osm.append({"id": 2, "name": "ATM", "lat": 35.99510, "lon": -78.89776, "brand": "", "wikidata": "", "group": "atm"})
    atm = rec("Wells Fargo ATM", 35.99454, -78.89774, "atm", "atm")                 # 62 m from an unnamed OSM ATM
    atm2 = rec("Truist - ATM", 35.9965, -78.8978, "atm", "atm")                      # 155 m: another ATM
    assert [r["name"] for r in mo.unmatched([near, far, chain, other, atm, atm2], osm)] == ["Starbucks", "Koumi", "Truist - ATM"]


def test_chain_branches_take_the_osm_name():
    osm = [{"id": i, "name": "Tropical Smoothie Cafe", "lat": 35 + i, "lon": -78, "brand": "Tropical Smoothie Cafe",
            "wikidata": "Q7845817", "group": "food"} for i in range(4)]
    osm += [{"id": 10 + i, "name": "Chipotle", "lat": 35 + i, "lon": -79, "brand": "Chipotle", "wikidata": "Q465751", "group": "food"}
            for i in range(5)]
    osm += [{"id": 20 + i, "name": "Shell", "lat": 35 + i, "lon": -77, "brand": "Shell", "wikidata": "Q110716465", "group": "fuel"}
            for i in range(5)]
    chains = mo.chain_names(osm)
    keys = mo.chain_keys(chains)
    assert mo.canonical(rec("Tropical Smoothie", 36, -78, wikidata="Q7845817"), chains, keys)["name"] == "Tropical Smoothie Cafe"
    r = mo.canonical(rec("Chipotle Mexican Grill", 36, -78), chains, keys)                  # no wikidata: by name words
    assert (r["name"], r["brand"], r["wikidata"], r["original_name"]) == ("Chipotle", "Chipotle", "Q465751", "Chipotle Mexican Grill")
    assert mo.canonical(rec("Shellys Diner", 36, -78), chains, keys)["name"] == "Shellys Diner"   # word boundary
    assert mo.canonical(rec("Shell Seafood", 36, -78), chains, keys)["name"] == "Shell Seafood"   # another category group
    q = mo.canonical(rec("Quick Stop", 36, -78, "gas_station", "gas_station", wikidata="Q110716465"), chains, keys)
    assert (q["name"], q["brand"]) == ("Quick Stop", "Shell")                                     # own name kept, brand added


def make_index(path):
    db = sqlite3.connect(path)
    db.executescript("""
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','2'),('region','t'),('osm_timestamp','');
        CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL, detail TEXT NOT NULL,
          lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL, osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL);
        CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL,
          brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
        CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        INSERT INTO place VALUES(1, 3, 'Sho Nuff Seafood', 'Durham 27701', 'amenity=restaurant', 360000000, -789000000, 30, 'n', 5);
        INSERT INTO poi_tag VALUES(1, 'restaurant', '', 'seafood', '', '', '');
        INSERT INTO place VALUES(2, 0, '1 Main Street', 'Durham 27701', '', 360010000, -789010000, 10, 'n', 6);
        INSERT INTO place_fts(rowid, name, context) SELECT id, name, context FROM place;
        """)
    return db


def test_merge_into_writes_search_1_3(tmp_path):
    db = make_index(tmp_path / "t.search.sqlite")
    gers = "08f2a100-0000-4000-8000-000000000001"
    added = rec("Koumi Japanese Restaurant", 36.0005, -78.9005, "japanese_restaurant", "restaurant", id=gers,
                brand="Koumi Group", datasets=["Foursquare", "Overture"], licenses=["Apache-2.0", "CDLA-Permissive-2.0"])
    dup = rec("Sho Nuff Seafood", 36.0002, -78.9002, "seafood_restaurant", "restaurant")
    counts = mo.merge_into(db, [added, dup], "2026-11-18.0")
    db.commit()
    assert counts["added"] == 1 and counts["matched_osm"] == 1
    rows = db.execute("SELECT id, name, context, detail, osm_type, osm_id, source FROM place ORDER BY id").fetchall()
    assert [r[6] for r in rows] == ["osm", "osm", "overture"]
    assert rows[2][1:6] == ("Koumi Japanese Restaurant", "Durham 27701", "amenity=restaurant", "o", mo.osm_id(gers))
    assert db.execute("SELECT amenity, cuisine, brand FROM poi_tag WHERE id = 3").fetchone() == ("restaurant", "japanese", "Koumi Group")
    assert db.execute("SELECT gers_id, datasets FROM overture_place").fetchall() == [(gers, "Foursquare;Overture")]
    assert db.execute("SELECT rowid FROM place_fts WHERE place_fts MATCH 'koumi'").fetchall() == [(3,)]
    assert db.execute("SELECT rowid FROM brand_fts WHERE brand_fts MATCH 'group'").fetchall() == [(3,)]
    meta = dict(db.execute("SELECT key, value FROM meta"))
    assert (meta["version"], meta["version_minor"], meta["overture_release"]) == ("1", "3", "2026-11-18.0")
