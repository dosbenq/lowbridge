"""US search shards (scripts/ww/us_search.py): two states' 1.4 files through fragments, adaptive shards on a shared tile, and back into one file."""
import json
import lzma
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import us_search as us  # noqa: E402
from addr_points import pack, unpack  # noqa: E402


def state_index(path, slug, lat, osm_id, street):
    db = sqlite3.connect(path)
    db.executescript("""
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL,
      detail TEXT NOT NULL, lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL,
      osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL, source TEXT NOT NULL DEFAULT 'osm');
    CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL,
      brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
    CREATE TABLE overture_place(id INTEGER PRIMARY KEY, gers_id TEXT NOT NULL, datasets TEXT NOT NULL, licenses TEXT NOT NULL, name TEXT NOT NULL);
    CREATE TABLE addr_street(id INTEGER PRIMARY KEY, name TEXT NOT NULL, context TEXT NOT NULL, locality TEXT NOT NULL,
      lat_e5 INTEGER NOT NULL, lon_e5 INTEGER NOT NULL, points BLOB NOT NULL);""")
    db.executemany("INSERT INTO meta VALUES(?,?)", [("region", slug), ("osm_timestamp", "2026-12-15T00:00:00Z"), ("address_sources", "NAD (PD)")])
    e7 = lambda v: round(v * 1e7)
    db.execute("INSERT INTO place VALUES(1,3,?,'x','amenity=fuel',?,?,30,'n',?,'osm')", (f"{slug} fuel", e7(lat), e7(-80.9), osm_id))
    db.execute("INSERT INTO poi_tag VALUES(1,'fuel','','','Shell','Q110716465','')")
    db.execute("INSERT INTO place VALUES(2,3,?,'x','shop=bakery',?,?,25,'o',?,'overture')", (f"{slug} bakery", e7(lat), e7(-80.9), osm_id + 1))
    db.execute("INSERT INTO overture_place VALUES(2,'g','Foursquare','Apache-2.0','b')")
    db.execute("INSERT INTO addr_street VALUES(1,?,'ctx','',?,?,?)", (street, *pack([(5, round(lat * 1e5), -8090000), (7, round(lat * 1e5) + 3, -8089990)])))
    db.commit()
    db.close()


def build(tmp_path):
    (tmp_path / "frag").mkdir()
    for slug, lat, oid, street in (("north-carolina", 35.06, 10, "Carowinds Boulevard"), ("south-carolina", 34.99, 20, "Gold Hill Road")):
        idx = tmp_path / f"{slug}.sqlite"
        state_index(idx, slug, lat, oid, street)
        counts = us.cut_fragment(idx, tmp_path / "frag" / f"{slug}.sqlite")
        assert counts["address_points"] == 2 and counts["places"] == 2
        (tmp_path / "frag" / f"{slug}.json").write_text(json.dumps({"counts": counts, "address_sources": [], "places_dropped_by_licence": {}}))
    out = tmp_path / "out"
    us.cmd_shards(str(tmp_path), str(out), ["north-carolina", "south-carolina"])
    return out, json.loads((out / "shards.json").read_text())["shards"]


def open_shard(tmp_path, out, c):
    p = tmp_path / "one.sqlite"
    p.write_bytes(lzma.decompress((out / "shards" / str(c["z"]) / str(c["x"]) / f"{c['y']}.search.sqlite.xz").read_bytes()))
    return sqlite3.connect(p)


def test_a_tile_on_the_state_line_holds_both_states(tmp_path):
    out, shards = build(tmp_path)
    assert len(shards) == 1 and set(shards[0]["states"]) == {"north-carolina", "south-carolina"}
    db = open_shard(tmp_path, out, shards[0])
    meta = dict(db.execute("SELECT key, value FROM meta"))
    assert meta["format"] == "lowbridge-search" and meta["version_minor"] == "4" and meta["license"] == "ODbL-1.0"
    assert db.execute("SELECT count(*) FROM place").fetchone()[0] == 4
    assert db.execute("SELECT count(*) FROM poi_tag").fetchone()[0] == 2
    assert db.execute("SELECT count(*) FROM overture_place").fetchone()[0] == 2
    assert db.execute("SELECT count(*) FROM brand_fts WHERE brand_fts MATCH 'shell'").fetchone()[0] == 2
    assert db.execute("SELECT count(*) FROM addr_fts WHERE addr_fts MATCH 'gold'").fetchone()[0] == 1


def test_a_tile_over_the_cap_splits_and_ids_stay_unique(tmp_path, monkeypatch):
    monkeypatch.setattr(us, "CAP", 1000)
    out, shards = build(tmp_path)
    assert len(shards) > 1 and all(c["z"] > 8 for c in shards)
    places, streets, points = [], [], 0
    for c in shards:
        db = open_shard(tmp_path, out, c)
        places += [r[0] for r in db.execute("SELECT id FROM place")]
        for i, a, b, blob in db.execute("SELECT id, lat_e5, lon_e5, points FROM addr_street"):
            streets.append(i)
            pts = unpack(a, b, blob)
            points += len(pts)
            assert {us.tile(p[1] / 1e5, p[2] / 1e5, c["z"]) for p in pts} == {(c["x"], c["y"])}
        db.close()
    assert len(places) == len(set(places)) == 4 and len(streets) == len(set(streets)) and points == 4


def test_join_gives_one_searchable_file(tmp_path, monkeypatch):
    monkeypatch.setattr(us, "CAP", 1000)
    out, _ = build(tmp_path)
    us.cmd_join(out, tmp_path / "joined.sqlite")
    db = sqlite3.connect(tmp_path / "joined.sqlite")
    assert db.execute("SELECT count(*) FROM place_fts WHERE place_fts MATCH 'bakery'").fetchone()[0] == 2
    assert db.execute("SELECT count(*) FROM addr_fts WHERE addr_fts MATCH 'carowinds OR gold'").fetchone()[0] >= 2
    assert db.execute("SELECT count(*) FROM brand_fts WHERE brand_fts MATCH 'shell'").fetchone()[0] == 2
