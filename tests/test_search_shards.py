"""WW-12 (#297): cutting a search index into zoom 8 shards keeps every row, its id and its text search (scripts/ww/search_shards.py).

A small index with the real schema (search.md v1.3) and places in two zoom 8 tiles. The NC numbers are in results/ww/WW-12.md.
"""
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import search_shards as ss  # noqa: E402

# (kind, name, context, detail, lat, lon, rank, osm_type, osm_id, source, brand, amenity)
ROWS = [
    (3, "Chipotle", "Durham 27705", "amenity=fast_food", 35.994, -78.899, 30, "n", 1, "osm", "Chipotle", "fast_food"),
    (3, "Bull City Burger", "Durham 27701", "amenity=restaurant", 35.996, -78.901, 30, "n", 2, "osm", "", "restaurant"),
    (3, "Charleys Cheesesteaks", "Charlotte 28277", "amenity=fast_food", 35.05, -80.84, 30, "o", 3, "overture", "", "fast_food"),
    (0, "500 West Main Street", "Durham 27701", "", 35.995, -78.903, 10, "w", 4, "osm", None, None),
]


def make_index(path):
    db = sqlite3.connect(path)
    db.executescript("""
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL,
      detail TEXT NOT NULL, lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL,
      osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL, source TEXT NOT NULL DEFAULT 'osm');
    CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL,
      brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
    CREATE TABLE overture_place(id INTEGER PRIMARY KEY, gers_id TEXT NOT NULL, datasets TEXT NOT NULL, licenses TEXT NOT NULL, name TEXT NOT NULL);
    CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
      tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    """)
    db.executemany("INSERT INTO meta VALUES(?,?)", [("format", "lowbridge-search"), ("version", "1"), ("version_minor", "3"), ("region", "t")])
    for i, (k, n, c, d, la, lo, rk, ot, oid, src, br, am) in enumerate(ROWS, 1):
        db.execute("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?,?)", (i, k, n, c, d, round(la * 1e7), round(lo * 1e7), rk, ot, oid, src))
        db.execute("INSERT INTO place_fts(rowid,name,context) VALUES(?,?,?)", (i, n, c))
        if am is not None:
            db.execute("INSERT INTO poi_tag VALUES(?,?,?,?,?,?,?)", (i, am, "", "", br, "", ""))
        if src == "overture":
            db.execute("INSERT INTO overture_place VALUES(?,?,?,?,?)", (i, "gers", "meta", "CDLA-Permissive-2.0", n))
    db.commit(); db.close()


def test_cut_keeps_rows_ids_and_search(tmp_path):
    idx = tmp_path / "t.search.sqlite"
    make_index(idx)
    out = tmp_path / "shards"
    ss.cut(str(idx), str(out))
    files = sorted(out.glob("8_*.search.sqlite"))
    assert len(files) == 2                      # Durham and Charlotte are in different zoom 8 tiles
    total = 0
    dbs = []
    for f in files:
        db = sqlite3.connect(f)
        dbs.append(db)
        total += db.execute("SELECT count(*) FROM place").fetchone()[0]
        meta = dict(db.execute("SELECT key, value FROM meta"))
        assert meta["version_minor"] == "3" and meta["shard_zoom"] == "8"
        x, y = ss.tile(*db.execute("SELECT lat_e7 / 1e7, lon_e7 / 1e7 FROM place LIMIT 1").fetchone())
        assert (int(meta["shard_x"]), int(meta["shard_y"])) == (x, y)
    assert total == len(ROWS)
    # ids are unchanged, so a result means the same row in a shard and in the whole index
    ids = sorted(r[0] for db in dbs for r in db.execute("SELECT id FROM place"))
    assert ids == [1, 2, 3, 4]
    # text search works inside a shard, and the Overture side table travels with its row
    hit = ss.search(dbs, "chipot", (35.994, -78.899))
    assert hit and hit[0][2] == "Chipotle"
    assert sum(db.execute("SELECT count(*) FROM overture_place").fetchone()[0] for db in dbs) == 1
    assert ss.search(dbs, "cheesesteak", (35.05, -80.84))[0][3] == "o3"


def test_tile_is_web_mercator_zoom_8():
    assert ss.tile(0, 0) == (128, 128)
    assert ss.tile(35.994, -78.899) == (71, 100)    # Durham
    assert ss.tile(35.05, -80.84) == (70, 101)      # Charlotte
