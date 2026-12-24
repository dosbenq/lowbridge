"""Build the UI tests' region fixture (US-44): a Durham road graph and a small Durham search index, in one folder.

    python3 -I app/Lowbridge/UITests/make_fixture.py <out-dir>

- `durham-ui.graph`: a copy of the committed tests/regression/durham.graph (cut-out of the NC graph, bbox -79.00,35.94,-78.84,36.06).
- `durham-ui.search.sqlite`: search index v1.2 built from app/TripPlanner/Tests/LowbridgeTripPlannerTests/Fixtures/durham_places.json
  (599 real Durham places, from the NC index). Standard library only. Contains data (c) OpenStreetMap contributors (ODbL).
Nothing is downloaded and nothing under data/ is read or written.
"""
import json
import shutil
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]


def build_search(places, dst):
    dst.unlink(missing_ok=True)
    db = sqlite3.connect(dst)
    db.executescript("""
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','2'),('region','north-carolina'),
      ('osm_timestamp','2026-12-14T21:21:00Z'),('built_at','ui-tests');
    CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL, detail TEXT NOT NULL,
      lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL, osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL);
    CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
      tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL, brand TEXT NOT NULL,
      brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
    CREATE INDEX poi_tag_amenity ON poi_tag(amenity); CREATE INDEX poi_tag_shop ON poi_tag(shop); CREATE INDEX poi_tag_tourism ON poi_tag(tourism);
    CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    """)
    for p in places:
        db.execute("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?)",
                   (p["id"], p["kind"], p["name"], p.get("context", ""), p.get("detail", ""), round(p["lat"] * 1e7), round(p["lon"] * 1e7),
                    p["rank"], p["osm"][0], int(p["osm"][1:])))
        tags = [p.get(k, "") or "" for k in ("amenity", "shop", "cuisine", "brand", "brand_wikidata", "tourism")]
        if p["kind"] == 3 and any(tags):
            db.execute("INSERT INTO poi_tag VALUES(?,?,?,?,?,?,?)", (p["id"], *tags))
        b = p.get("brand") or ""
        if b and b.lower() not in p["name"].lower():
            db.execute("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", (p["id"], b))
    db.execute("INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place")
    db.commit()
    db.execute("VACUUM")
    db.close()


# NAV-24 (US-27): the real Durham places in the fixture have no amenity=parking near the test destination, so the arrival
# card's "parking nearby" list would only ever show its empty state. Two lots, marked as made up by their names, make it
# testable: ~70 m and ~190 m from Durham Bulls Athletic Park (the destination of the UI test drive). Test data only.
TEST_PARKING = [
    {"id": 1999001, "kind": 3, "name": "UI test parking A", "context": "Durham 27701", "detail": "amenity=parking", "amenity": "parking",
     "lat": 35.99212, "lon": -78.90405, "rank": 20, "osm": "w9990001"},
    {"id": 1999002, "kind": 3, "name": "UI test parking B", "context": "Durham 27701", "detail": "amenity=parking", "amenity": "parking",
     "lat": 35.99060, "lon": -78.90600, "rank": 20, "osm": "w9990002"},
]


# The Walk tile lists parks by `detail`, and the only one in the fixture (Duke Gardens) is past walking range of the test point.
# One made-up park ~160 m from it, so the list has a park in it. Test data only.
TEST_PARKS = [
    {"id": 1999003, "kind": 3, "name": "UI test park", "context": "Durham 27701", "detail": "leisure=park",
     "lat": 35.99500, "lon": -78.90350, "rank": 25, "osm": "w9990003"},
]


def main(out):
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT / "tests/regression/durham.graph", out / "durham-ui.graph")
    places = json.loads((ROOT / "app/TripPlanner/Tests/LowbridgeTripPlannerTests/Fixtures/durham_places.json").read_text())["places"] + TEST_PARKING + TEST_PARKS
    build_search(places, out / "durham-ui.search.sqlite")
    print(f"fixture in {out}: graph {(out / 'durham-ui.graph').stat().st_size} bytes, {len(places)} places")


if __name__ == "__main__":
    main(sys.argv[1])
