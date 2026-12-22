"""The small packed US set of the Swift tests (app/Search/Tests/LowbridgeSearchTests/us-set): made-up rows around three real cities.

  uv run --with pmtiles python scripts/ww/make_search_fixture.py app/Search/Tests/LowbridgeSearchTests/us-set
"""
import hashlib
import json
import lzma
import shutil
import sys
import tempfile
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import us_search as us  # noqa: E402

E7 = 10**7
POI = [   # state, name, context, detail, lat, lon, rank, (amenity, shop, cuisine, brand, wikidata, tourism)
    ("washington", "Space Needle", "Seattle 98109", "tourism=attraction", 47.6206, -122.3493, 35, ("", "", "", "", "", "attraction")),
    ("washington", "Emerald Beans", "Seattle 98104", "amenity=cafe", 47.6040, -122.3300, 30, ("cafe", "", "coffee_shop", "", "", "")),
    ("washington", "Shell", "Seattle 98109", "amenity=fuel", 47.6230, -122.3400, 30, ("fuel", "", "", "Shell", "Q110716465", "")),
    ("washington", "Harbor Credit Union", "Seattle 98101", "amenity=atm", 47.6090, -122.3350, 25, ("atm", "", "", "", "", "")),
    ("washington", "Starbucks", "Bellevue 98004", "amenity=cafe", 47.6150, -122.2000, 30, ("cafe", "", "coffee_shop", "Starbucks", "Q37158", "")),
    ("texas", "Lone Star Roasters", "Austin 78701", "amenity=cafe", 30.2690, -97.7420, 30, ("cafe", "", "coffee_shop", "", "", "")),
    ("texas", "Bat Bridge Coffee", "", "amenity=cafe", 30.2600, -97.7450, 30, ("cafe", "", "coffee_shop", "", "", "")),
    ("texas", "Starbucks", "Austin 78704", "amenity=cafe", 30.2500, -97.7600, 30, ("cafe", "", "coffee_shop", "Starbucks", "Q37158", "")),
]
TOWNS = [("washington", "Seattle", 47.6038, -122.3301), ("washington", "Bellevue", 47.6144, -122.1923),
         ("texas", "Austin", 30.2711, -97.7437), ("district-of-columbia", "Washington", 38.8950, -77.0365)]
DOORS = [("washington", "700 Harrison Street", "98109", 47.6219, -122.3410)]    # an OSM address row that knows its ZIP but not its city
STREETS = [("washington", "Harrison Street", "Bothell 98011", [(700, 4776000, -12220500)]),
           ("washington", "Pine Street", "Seattle 98101", [(500, 4761200, -12233600), (510, 4761210, -12233580)]),
           ("texas", "Pine Street", "Austin 78702", [(20, 3026500, -9772000)]),
           ("district-of-columbia", "Pennsylvania Avenue Northwest", "Washington 20500", [(1500, 3889800, -7703400), (1600, 3889767, -7703655)]),
           ("maryland", "Pennsylvania Avenue", "Upper Marlboro 20772", [(1600, 3882000, -7675000)])]


def main(dest):
    tmp, dest = Path(tempfile.mkdtemp()), Path(dest)
    tiles = defaultdict(lambda: ([], []))
    n = 0
    for st, name, ctx, detail, lat, lon, rank, tags in POI:
        n += 1
        tiles[us.tile(lat, lon, 9)][0].append((st, (3, name, ctx, detail, round(lat * E7), round(lon * E7), rank, "n", n, "osm", *tags, None, None, None, None)))
    for st, name, lat, lon in TOWNS:
        n += 1
        tiles[us.tile(lat, lon, 9)][0].append((st, (2, name, "", "city", round(lat * E7), round(lon * E7), 95, "n", n, "osm", *[None] * 10)))
    for st, name, ctx, lat, lon in DOORS:
        n += 1
        tiles[us.tile(lat, lon, 9)][0].append((st, (0, name, ctx, "", round(lat * E7), round(lon * E7), 10, "n", n, "osm", *[None] * 10)))
    for st, name, ctx, pts in STREETS:
        tiles[us.tile(pts[0][1] / 1e5, pts[0][2] / 1e5, 9)][1].append((st, name, ctx, "", pts))
    meta = defaultdict(lambda: {"osm_timestamp": "2026-12-15T00:00:00Z", "address_sources": "fixture"})
    ids, done = {"place": 0, "addr": 0}, []
    for (x, y), (places, addrs) in sorted(tiles.items()):
        f = tmp / "one.sqlite"
        info, ids = us.write_shard(f, 9, x, y, places, addrs, meta, ids)
        raw = f.read_bytes()
        packed = lzma.compress(raw, preset=6)
        p = tmp / "out" / "shards" / "9" / str(x) / f"{y}.search.sqlite.xz"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(packed)
        done.append({"z": 9, "x": x, "y": y, "size": len(packed), "sha256": hashlib.sha256(packed).hexdigest(), "raw_sha256": hashlib.sha256(raw).hexdigest(), **info})
    (tmp / "out" / "shards.json").write_text(json.dumps({"cap": us.CAP, "min_zoom": 8, "max_zoom": 13, "states": {}, "shards": done}))
    us.cmd_pack(str(tmp / "out"), str(dest))
    (dest / "LICENSES.txt").unlink()
    shutil.rmtree(tmp)


if __name__ == "__main__":
    main(sys.argv[1])
