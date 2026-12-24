"""scripts/walk/walk_tiles.py: what a walker may use, the tile bytes, and a small extract built end to end."""
import importlib.util
import lzma
from array import array
from pathlib import Path

import osmium

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("walk_tiles", ROOT / "scripts" / "walk" / "walk_tiles.py")
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)


def test_walkable():
    assert W.walkable({"highway": "motorway"}) is None
    assert W.walkable({"highway": "residential", "foot": "no"}) is None
    assert W.walkable({"highway": "service", "access": "private"}) is None
    assert W.walkable({"highway": "service", "access": "private", "foot": "yes"}) is not None
    assert W.walkable({"highway": "primary", "sidewalk": "both"}) == (W.PRIMARY, W.SW_YES)
    assert W.walkable({"highway": "secondary", "sidewalk": "no"}) == (W.SECONDARY, W.SW_NO)
    assert W.walkable({"highway": "secondary", "sidewalk:both": "separate"}) == (W.SECONDARY, W.SW_SEPARATE)
    assert W.walkable({"highway": "tertiary"}) == (W.TERTIARY, W.SW_UNKNOWN)
    assert W.walkable({"highway": "footway", "footway": "sidewalk", "lit": "yes"}) == (W.SIDEWALK, W.B_LIT)
    kind, bits = W.walkable({"highway": "footway", "footway": "crossing", "crossing": "traffic_signals"})
    assert kind == W.CROSSING and bits & W.B_SIGNALS and bits & W.B_MARKED
    assert W.walkable({"highway": "path"}) == (W.PATH, W.B_UNPAVED)


def test_node_bits():
    assert W.node_bits({"highway": "crossing", "crossing": "unmarked"}) == W.N_CROSSING | W.N_UNMARKED
    assert W.node_bits({"highway": "crossing", "crossing:markings": "zebra"}) == W.N_CROSSING | W.N_MARKED
    assert W.node_bits({"barrier": "gate", "access": "private"}) == W.N_BLOCKED
    assert W.node_bits({"barrier": "bollard", "access": "no", "foot": "yes"}) == 0


def test_varints():
    assert W.varints([0, 1, 127, 128, 300]) == bytes([0, 1, 127, 0x80, 1, 0xAC, 2])
    assert W.varints(W.zigzag([0, -1, 1, -2])) == bytes([0, 1, 2, 3])


def test_a_way_is_split_between_tiles_and_keeps_the_joint():
    # two points either side of a zoom-12 tile edge
    lons = array("i", [-78925000, -78924000, -78750000])
    way = (1, W.FOOTWAY, 0, "", array("q", [1, 2, 3]), array("i", [35990000] * 3), lons, array("B", [0, 0, 0]))
    pieces = list(W.split_by_tile(way))
    assert len(pieces) == 1 or all(len(p[4]) >= 2 for _, p in pieces)
    far = (1, W.FOOTWAY, 0, "", array("q", [1, 2, 3]), array("i", [35990000] * 3), array("i", [-79100000, -78900000, -78700000]), array("B", [0, 0, 0]))
    pieces = list(W.split_by_tile(far))
    assert [list(p[4]) for _, p in pieces] == [[1, 2], [2, 3]]


def test_a_crossing_is_named_for_the_street_not_the_trail():
    def way(wid, kind, name, ids):
        n = len(ids)
        return (wid, kind, 0, name, array("q", ids), array("i", [35990000] * n), array("i", [-78900000 + i for i in ids]), array("B", [0] * n))
    road = way(1, W.RESIDENTIAL, "Sandy Creek Drive", [1, 2, 3])
    over_road = way(2, W.CROSSING, "Mine Creek Greenway", [4, 2, 5])
    over_nothing_named = way(3, W.CROSSING, "Mine Creek Greenway", [6, 7])
    named, _ = W.borrow_names([road, over_road, over_nothing_named])
    assert [w[3] for w in named] == ["Sandy Creek Drive", "Sandy Creek Drive", ""]


def test_extract_and_tiles(tmp_path):
    src = tmp_path / "town.osm.pbf"
    with osmium.SimpleWriter(str(src)) as w:
        def node(i, x, y, tags=None):
            w.add_node(osmium.osm.mutable.Node(id=i, location=(-78.9 + x, 35.99 + y), tags=tags or {}))
        node(1, 0, 0)
        node(2, 0.002, 0, {"highway": "crossing", "crossing": "marked"})
        node(3, 0.004, 0)
        node(4, 0, 0.0001)
        node(5, 0.004, 0.0001)
        w.add_way(osmium.osm.mutable.Way(id=10, nodes=[1, 2, 3], tags={"highway": "secondary", "name": "Main Street"}))
        w.add_way(osmium.osm.mutable.Way(id=11, nodes=[4, 5], tags={"highway": "footway", "footway": "sidewalk"}))
        w.add_way(osmium.osm.mutable.Way(id=12, nodes=[1, 3], tags={"highway": "motorway"}))
    work = tmp_path / "work"
    name, info = W.extract_one(src, work)
    assert name == "town" and info["ways"] == 2
    block = next(p for p in (work / "blocks").iterdir() if p.is_dir())
    _, built = W.build_block(block, work)
    assert built["ways"] == 2 and built["borrowed"] == {"sidewalk": 1}
    tiles = list((work / "tiles").glob("*/*.walk.xz"))
    data = b"".join(lzma.decompress(t.read_bytes()) for t in tiles)
    assert data.startswith(b"LBWK\x01") and b"Main Street" in data
    # a second run skips what is done
    assert W.extract_one(src, work)[1]["ways"] == 2
    assert W.build_block(block, work)[1] == built
