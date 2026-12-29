"""Search 1.4: address points and places of every category (scripts/searchq/add_overture.py)."""

import importlib.util
import sqlite3
from pathlib import Path

ROOT = Path(__file__).parent.parent
spec = importlib.util.spec_from_file_location("add_overture", ROOT / "scripts/searchq/add_overture.py")
ao = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ao)


def unpack(blob):
    vals, x, s = [], 0, 0
    for b in blob:
        x |= (b & 0x7F) << s
        if b & 0x80:
            s += 7
        else:
            vals.append(x)
            x, s = 0, 0
    out, n = {}, 0
    for i in range(0, len(vals), 3):
        n += vals[i]
        out[n] = (vals[i + 1], vals[i + 2])
    return out


def test_pack_round_trip():
    points = {518: (3599220, -7890990), 510: (3599200, -7890950), 12045: (3601000, -7880000)}
    lat0, lon0, blob = ao.pack(points)
    assert {n: (lat0 + a, lon0 + b) for n, (a, b) in unpack(blob).items()} == points


def test_street_names_read_as_people_write_them():
    assert ao.title("AMBERGATE Lane") == "Ambergate Lane"
    assert ao.title("US HIGHWAY 70") == "US Highway 70"
    assert ao.title("NC HIGHWAY 54", "NC") == "NC Highway 54"
    assert ao.title("1ST Street") == "1st Street"
    assert ao.title("WINSTON-SALEM") == "Winston-Salem"


def test_addresses_one_row_per_street_zip_and_city():
    db = sqlite3.connect(":memory:")
    rows = [("518", "MOREHEAD Avenue", "27701", "DURHAM", "DURHAM", 35.9922, -78.9099),
            ("518", "MOREHEAD Avenue", "27701", "DURHAM", "DURHAM", 35.9923, -78.9098),   # a second unit at the same door
            ("520A", "MOREHEAD Avenue", "27701", "DURHAM", "DURHAM", 35.9925, -78.9101),
            ("518", "MOREHEAD Avenue", "28052", "GASTONIA", None, 35.26, -81.19),
            ("", "MOREHEAD Avenue", "27701", "DURHAM", "DURHAM", 35.99, -78.90),           # no number
            ("12", None, "27701", "DURHAM", "DURHAM", 35.99, -78.90)]                       # no street
    assert ao.add_addresses(db, rows) == (2, 3)
    got = {c: (n, sorted(unpack(b))) for n, c, b in db.execute("SELECT name, context, points FROM addr_street")}
    assert got == {"Durham 27701": ("Morehead Avenue", [518, 520]), "Gastonia 28052": ("Morehead Avenue", [518])}
    hit = db.execute("SELECT count(*) FROM addr_fts WHERE addr_fts MATCH 'morehead AND gastonia'").fetchone()[0]
    assert hit == 1


def record(**kw):
    r = {"id": "0123456789abcdef", "name": "Durham Family Dentistry", "cat": "dentist", "basic_category": "dental_clinic", "brand": None,
         "brand_wikidata": None, "confidence": 0.95, "operating_status": "open", "datasets": ["meta", "Overture"],
         "licenses": ["CDLA-Permissive-2.0"] * 2, "update_times": ["2026-06-01", None], "locality": "Durham", "postcode": "27701-1234",
         "lat": 35.99, "lon": -78.9}
    r.update(kw)
    return r


def test_place_filter():
    keep = lambda **kw: bool(ao.place_records([record(**kw)], "2026-11-18.0"))
    assert keep()
    assert keep(operating_status=None)
    assert keep(cat=None, basic_category=None)
    assert not keep(operating_status="permanently_closed")
    assert not keep(confidence=0.5)
    assert not keep(datasets=["BrightQuery", "Overture"])
    assert not keep(update_times=["2021-01-01", None])
    assert not keep(cat="coffee_shop", basic_category="coffee_shop")   # merge_overture's categories


def test_a_sure_landmark_needs_no_other_provider():
    keep = lambda **kw: bool(ao.place_records([record(**kw)], "2026-11-18.0"))
    own = {"datasets": ["BrightQuery", "Overture", "Overture-signals"], "licenses": ["CDLA-Permissive-2.0"] * 3, "update_times": [None] * 3}
    assert keep(name="The Art Institute Of Chicago", cat="art_museum", basic_category="museum", confidence=0.97, **own)
    assert not keep(cat="art_museum", basic_category="museum", confidence=0.85, **own)
    assert not keep(basic_category="dental_clinic", confidence=0.97, **own)


def test_places_are_added_once_and_existing_places_win():
    db = sqlite3.connect(":memory:")
    db.executescript("""
        CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT,
          osm_type TEXT, osm_id INT, source TEXT NOT NULL DEFAULT 'osm');
        CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT, shop TEXT, cuisine TEXT, brand TEXT, brand_wikidata TEXT, tourism TEXT);
        CREATE TABLE overture_place(id INTEGER PRIMARY KEY, gers_id TEXT NOT NULL, datasets TEXT NOT NULL, licenses TEXT NOT NULL, name TEXT NOT NULL);
        CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id');
        CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='');
        INSERT INTO place VALUES(1, 3, 'Bull City Cycles', 'Durham 27701', 'shop=bicycle', 359950000, -789000000, 25, 'n', 1, 'osm');
    """)
    recs = ao.place_records([
        record(),
        record(id="1123456789abcdef", lat=35.9901),                                        # the same dentist again
        record(id="2123456789abcdef", name="Bull City Cycles", cat="bicycle_shop", basic_category="bicycle_shop", lat=35.9951),   # in OSM already
        record(id="3123456789abcdef", name="Oak Street Apartments", cat="apartments", basic_category="housing", lat=36.05, brand="Duke Health",
               datasets=["Foursquare", "Overture"]),
    ], "2026-11-18.0")
    assert ao.add_places(db, recs)["added"] == 2
    rows = db.execute("SELECT name, context, source, rank FROM place WHERE id > 1 ORDER BY name").fetchall()
    assert rows == [("Durham Family Dentistry", "Durham 27701", "overture", ao.RANK), ("Oak Street Apartments", "Durham 27701", "overture", ao.RANK)]
    assert [r[0] for r in db.execute("SELECT datasets FROM overture_place")] == ["Foursquare;Overture"]   # only where a credit is owed
    assert db.execute("SELECT count(*) FROM place_fts WHERE place_fts MATCH 'dentistry'").fetchone()[0] == 1
    assert db.execute("SELECT count(*) FROM brand_fts WHERE brand_fts MATCH 'duke'").fetchone()[0] == 0   # found by name only
