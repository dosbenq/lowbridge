"""Adding places to a published search set (scripts/ww/patch_search.py), on a set of two small shards."""

import json
import lzma
import sqlite3
import sys
from pathlib import Path

import pytest

pytest.importorskip("pmtiles")

ROOT = Path(__file__).parent.parent
sys.path[:0] = [str(ROOT / "scripts/ww"), str(ROOT / "scripts")]
import patch_search as ps  # noqa: E402
import us_search as us  # noqa: E402

LAT, LON = 36.0, -78.9


def poi(name, detail, lat, lon, ot, oid, rank=30, source="osm"):
    tags = ("", "", "", "", "", "museum") if detail == "tourism=museum" else (None,) * 6
    return ("north-carolina", (3, name, "Durham 27704", detail, round(lat * 1e7), round(lon * 1e7), rank, ot, oid, source, *tags,
                               None, None, None, None))


def published(folder, shards):
    """A set as `us_search.py pack` writes one, from {(z, x, y): rows}."""
    from pmtiles.tile import Compression, TileType, zxy_to_tileid
    from pmtiles.writer import Writer
    folder.mkdir()
    meta = {"north-carolina": {"osm_timestamp": "2026-12-15", "address_sources": "", "overture_license": ""}}
    ids, entries, packed = {"place": 0, "addr": 0}, [], {}
    for key in sorted(shards, key=lambda k: zxy_to_tileid(*k)):
        tmp = folder / "shard.sqlite"
        info, ids = us.write_shard(tmp, *key, shards[key], [], meta, ids)
        raw = tmp.read_bytes()
        tmp.unlink()
        packed[key] = lzma.compress(raw)
        entries.append(ps.entry(key, raw, packed[key], info["states"], info["places"], 0))
    with open(folder / "search.pmtiles", "wb") as f:
        w = Writer(f)
        for key, data in packed.items():
            w.write_tile(zxy_to_tileid(*key), data)
        w.finalize({"tile_type": TileType.UNKNOWN, "tile_compression": Compression.NONE, "min_zoom": 8, "max_zoom": 13,
                    "min_lon_e7": -1800000000, "min_lat_e7": -850000000, "max_lon_e7": 1800000000, "max_lat_e7": 850000000,
                    "center_zoom": 8, "center_lon_e7": 0, "center_lat_e7": 0}, {"format": "lowbridge-search-shards"})
    (folder / "LICENSES.txt").write_text("licences")
    files = [{"name": n, "size": (folder / n).stat().st_size, "sha256": ps.sha_file(folder / n)} for n in ("search.pmtiles", "LICENSES.txt")]
    (folder / "manifest.json").write_text(json.dumps({"format": "lowbridge-search-shards", "format_major": 1, "files": files,
                                                      "states": {"north-carolina": {"places": ids["place"]}}, "shards": entries}))


def osm(name, detail, lat, lon, ot, oid, rank=55, listed=False, ext=None, kind=3, tags=None):
    return {"kind": kind, "name": name, "detail": detail, "lat": lat, "lon": lon, "rank": rank, "ot": ot, "oid": oid, "ctx": "",
            "ext": ext, "tags": tags, "listed": listed}


def test_patching_a_set(tmp_path):
    here, far = (8, *ps.tile(LAT, LON)), (8, *ps.tile(35.0, -80.0))
    old, work, out = tmp_path / "set", tmp_path / "work", tmp_path / "out"
    published(old, {here: [poi("Museum of Life", "tourism=museum", LAT, LON, "w", 1, rank=35),
                           poi("Old Cafe", "amenity=cafe", LAT, LON + 0.001, "n", 2),
                           poi("Art House", "overture=museum", LAT + 0.01, LON, "o", 3, rank=15, source="overture"),
                           poi("Big Airport", "overture=airport", LAT + 0.065, LON, "o", 5, rank=15, source="overture"),     # 1.7 km off
                           poi("Wide Park", "overture=park", LAT - 0.02, LON, "o", 6, rank=15, source="overture")],         # inside its ground
                    far: [poi("Far Diner", "amenity=restaurant", 35.0, -80.0, "n", 4)]})
    work.mkdir()
    rows = [osm("Museum of Life", "tourism=museum", LAT + 0.002, LON, "r", 10),        # the grounds of the listed building
            osm("Art House", "tourism=museum", LAT + 0.0101, LON, "r", 11),            # takes the place of the Overture row
            osm("Big Airport", "aeroway=aerodrome", LAT + 0.05, LON, "w", 12),
            osm("Big Airport", "aeroway=aerodrome", LAT + 0.051, LON, "r", 13),        # the same airport drawn twice
            osm("Old Cafe", "amenity=cafe", LAT, LON + 0.001, "n", 2, listed=True),    # its own Wikidata entry: ranks higher
            osm("New Shop", "shop=books", LAT, LON, "n", 14, listed=True),             # opened since the set was built
            osm("Wide Park", "leisure=park", LAT - 0.03, LON, "r", 15, ext=[LAT - 0.04, LON - 0.02, LAT - 0.01, LON + 0.02]),
            osm("100 Main Street", "", LAT, LON, "r", 10, rank=10, kind=0)]
    (work / "osm.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    (work / "osm.json").write_text(json.dumps({"osm_timestamp": "2026-12-28"}))
    landmark = {"brand": "", "wikidata": "", "kind": "museum", "locality": "Durham", "postcode": "27701"}
    (work / "overture.jsonl").write_text("".join(json.dumps(landmark | r) + "\n" for r in (
        {"id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", "name": "Hall of Wonders", "lat": LAT + 0.02, "lon": LON},
        {"id": "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee", "name": "Museum of Life", "lat": LAT, "lon": LON},        # already listed
        {"id": "cccccccc-bbbb-cccc-dddd-eeeeeeeeeeee", "name": "Hall of Wonders", "lat": LAT + 0.0235, "lon": LON})))   # the same, 390 m on

    ps.scan(str(old), str(work), 2)
    ps.plan(str(work))
    ps.apply(str(old), str(work), str(out), 2)
    assert not (out / "parts").exists()
    with pytest.raises(SystemExit) as done:
        ps.verify(str(old), str(work), str(out), 2)
    assert not done.value.code

    new = ps.Set(out)
    path = tmp_path / "here.sqlite"
    db = ps.open_blob(path, lzma.decompress(new.packed(here)))
    got = {(n, d, t, i, rank) for n, d, t, i, rank in db.execute("SELECT name, detail, osm_type, osm_id, rank FROM place WHERE kind = 3")}
    gers = ps.sys.modules["merge_overture"].osm_id("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
    assert got == {("Museum of Life", "tourism=museum", "w", 1, 55), ("Old Cafe", "amenity=cafe", "n", 2, 55),
                   ("Art House", "tourism=museum", "r", 11, 55), ("Big Airport", "aeroway=aerodrome", "w", 12, 55),
                   ("Wide Park", "leisure=park", "r", 15, 55), ("Hall of Wonders", "overture=museum", "o", gers, 15)}
    assert db.execute("SELECT name, context FROM place WHERE kind = 0").fetchall() == [("100 Main Street", "Durham 27704")]
    assert db.execute("SELECT count(*) FROM place_fts WHERE place_fts MATCH 'airport'").fetchone()[0] == 1
    assert dict(db.execute("SELECT key, value FROM meta"))["patched_from"] == "us-20261217-v1"
    assert new.packed(far) == ps.Set(old).packed(far)      # a shard with nothing to add keeps its bytes
    assert new.manifest["states"]["north-carolina"]["places"] == sum(c["places"] for c in new.manifest["shards"])


def test_a_place_on_ground_without_a_shard_gets_one():
    shards = {(9, *ps.tile(LAT, LON, 9))}
    assert ps.shard_for(shards, LAT, LON) == ((9, *ps.tile(LAT, LON, 9)), False)
    z8 = ps.tile(LAT, LON)
    x, y = ps.tile(LAT, LON, 9)
    sibling_lon = LON + (0.71 if x % 2 == 0 else -0.71)       # the other half of the same zoom 8 tile
    assert ps.tile(LAT, sibling_lon) == z8 and ps.tile(LAT, sibling_lon, 9) != (x, y)
    assert ps.shard_for(shards, LAT, sibling_lon) == ((9, *ps.tile(LAT, sibling_lon, 9)), True)
    assert ps.shard_for(shards, 21.3, -157.8) == ((8, *ps.tile(21.3, -157.8)), True)
