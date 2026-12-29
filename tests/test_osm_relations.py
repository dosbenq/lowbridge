"""Places mapped as OpenStreetMap relations: the search index (scripts/build_search_index.py) and the app's landmark table."""

import importlib.util
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

pytest.importorskip("osmium")

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
spec = importlib.util.spec_from_file_location("build_landmarks", ROOT / "scripts/landmarks/build_landmarks.py")
bl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bl)


def node(i, lat, lon, **tags):
    return f'<node id="{i}" version="1" lat="{lat}" lon="{lon}">{xml(tags)}</node>'


def xml(tags):
    return "".join(f'<tag k="{k.replace("__", ":")}" v="{v}"/>' for k, v in tags.items())


def way(i, refs, **tags):
    return f'<way id="{i}" version="1">{"".join(f"<nd ref={chr(34)}{r}{chr(34)}/>" for r in refs)}{xml(tags)}</way>'


def relation(i, members, **tags):
    return f'<relation id="{i}" version="1">{"".join(f"<member type={chr(34)}{t}{chr(34)} ref={chr(34)}{r}{chr(34)} role={chr(34)}{x}{chr(34)}/>" for t, r, x in members)}{xml(tags)}</relation>'


@pytest.fixture()
def extract(tmp_path):
    """A museum drawn as a relation, a lot named after it, an airport drawn as a way, and a city."""
    body = [node(1, 41.8790, -87.6245), node(2, 41.8790, -87.6229), node(3, 41.8802, -87.6229), node(4, 41.8802, -87.6245),
            node(5, 41.8850, -87.6300, place="city", name="Chicago"),
            node(6, 41.780, -87.760), node(7, 41.790, -87.750),
            node(8, 41.8780, -87.6240, amenity="parking", name="Art Institute Parking"),
            way(10, [1, 2, 3, 4, 1]),
            way(11, [6, 7], aeroway="aerodrome", name="Chicago Midway International Airport", iata="MDW", wikidata="Q1"),
            relation(20, [("way", 10, "outer")], type="multipolygon", tourism="museum", name="The Art Institute of Chicago", wikidata="Q2",
                     short_name="Art Institute", name__fr="Institut d'art", name__es="Instituto de Arte", name__de="Kunstinstitut"),
            relation(21, [("way", 10, "outer")], type="multipolygon", building="yes", name="Some Block")]
    path = tmp_path / "x.osm"
    path.write_text(f'<?xml version="1.0" encoding="UTF-8"?><osm version="0.6" generator="test">{"".join(body)}</osm>')
    return path


def test_the_index_has_relations_and_airports(extract, tmp_path):
    out = tmp_path / "x.search.sqlite"
    subprocess.run([sys.executable, "-I", str(ROOT / "scripts/build_search_index.py"), str(extract), str(out), "illinois"], check=True)
    db = sqlite3.connect(out)
    rows = {n: (d, rank, t, i, round(la / 1e7, 3), round(lo / 1e7, 3))
            for n, d, rank, t, i, la, lo in db.execute("SELECT name, detail, rank, osm_type, osm_id, lat_e7, lon_e7 FROM place WHERE kind = 3")}
    assert rows["The Art Institute of Chicago"] == ("tourism=museum", 55, "r", 20, 41.880, -87.624)
    assert rows["Chicago Midway International Airport"][:2] == ("aeroway=aerodrome", 55)
    assert rows["Art Institute Parking"][:2] == ("amenity=parking", 30)
    assert "Some Block" not in rows
    assert db.execute("SELECT count(*) FROM place_fts WHERE place_fts MATCH 'institute'").fetchone()[0] == 2


def test_the_landmark_table(extract):
    rows = {r["name"]: r for r in bl.read(str(extract))}
    assert set(rows) == {"The Art Institute of Chicago", "Chicago Midway International Airport"}
    museum = rows["The Art Institute of Chicago"]
    assert (museum["osm"], museum["kind"], museum["town"], museum["other"]) == ("r20", "tourism=museum", "Chicago", ["Art Institute"])
    assert rows["Chicago Midway International Airport"]["other"] == ["MDW Airport"]


def test_a_place_mapped_twice_is_listed_once(tmp_path):
    """A museum's grounds around its building, a preserve with a label node tagged as a park, an outline drawn twice, a lot named
    after the museum, and a museum of the same name in another town."""
    def square(first, lat, lon, size):
        corners = [(lat, lon), (lat, lon + size), (lat + size, lon + size), (lat + size, lon)]
        refs = list(range(first, first + 4))
        return [node(i, a, o) for i, (a, o) in zip(refs, corners)], refs + [first]
    grounds, g = square(1, 36.000, -78.910, 0.012)
    building, b = square(11, 36.001, -78.909, 0.001)
    woods, w = square(21, 35.000, -79.000, 0.100)
    body = grounds + building + woods + [
        node(31, 35.090, -78.910, leisure="park", name="Long Preserve"),
        node(32, 36.200, -78.700, tourism="museum", name="Museum of Life"),
        way(40, g), way(41, b, tourism="museum", name="Museum of Life"), way(42, w),
        way(43, b, amenity="parking", name="Museum of Life"),
        relation(50, [("way", 40, "outer")], type="multipolygon", tourism="museum", name="Museum of Life", wikidata="Q1", addr__city="Durham"),
        relation(51, [("way", 42, "outer")], type="boundary", leisure="nature_reserve", name="Long Preserve"),
        relation(52, [("way", 42, "outer")], type="boundary", leisure="nature_reserve", name="Short Preserve"),
        relation(53, [("way", 42, "outer")], type="multipolygon", leisure="nature_reserve", name="Short Preserve")]
    path, out = tmp_path / "x.osm", tmp_path / "x.search.sqlite"
    path.write_text(f'<?xml version="1.0" encoding="UTF-8"?><osm version="0.6" generator="test">{"".join(body)}</osm>')
    subprocess.run([sys.executable, "-I", str(ROOT / "scripts/build_search_index.py"), str(path), str(out), "north-carolina"], check=True)
    rows = sqlite3.connect(out).execute("SELECT name, detail, osm_type, osm_id, rank FROM place WHERE kind = 3").fetchall()
    assert sorted(rows) == [("Long Preserve", "leisure=park", "n", 31, 25), ("Museum of Life", "amenity=parking", "w", 43, 30),
                            ("Museum of Life", "tourism=museum", "n", 32, 35), ("Museum of Life", "tourism=museum", "w", 41, 55),
                            ("Short Preserve", "leisure=nature_reserve", "r", 52, 25)]


def test_fame_grows_with_the_languages_that_name_a_place():
    tags = {"name": "x", "wikidata": "Q"}
    assert bl.fame(tags)[0] == 1
    assert bl.fame(tags | {f"name:{c}": "x" for c in ("fr", "de", "es", "it", "ja", "zh")})[0] == 4
    assert bl.landmark({"name": "x", "wikidata": "Q", "amenity": "place_of_worship"}) is None
    assert bl.landmark({"name": "x", "wikidata": "Q", "leisure": "park"}) is None
    assert bl.landmark({"name": "x", "wikidata": "Q", "leisure": "park"}, relation=True)   # the search data has no relations
    assert bl.landmark({"name": "x", "tourism": "museum"}) is None


def test_a_very_tall_building_is_a_well_known_place():
    tags = {"name": "Willis Tower", "building": "commercial", "height": "442", "wikidata": "Q29294",
            "name:he": "a", "name:ja": "b", "name:ru": "c"}
    assert bl.landmark(tags)[0] == "building=skyscraper"
    assert bl.landmark({**tags, "height": "40"}) is None
    assert bl.landmark({k: v for k, v in tags.items() if k != "name:ru"}) is None


def test_airstrips_and_chain_branches_are_not_raised():
    from search_features import feature
    field = {"name": "x", "aeroway": "aerodrome", "wikidata": "Q"}
    assert feature(field | {"iata": "LGA"}) == ("aeroway=aerodrome", 55)
    assert feature(field | {"faa": "W75"}) == ("aeroway=aerodrome", 55)
    assert feature(field) == ("aeroway=aerodrome", 40)                       # no code: listed, not raised
    assert feature(field | {"faa": "13KY"}) is None                          # private use
    assert feature(field | {"access": "private"}) is None
    assert feature(field | {"access": "private", "iata": "XYZ"}) == ("aeroway=aerodrome", 55)
    assert feature({"amenity": "fast_food", "wikidata": "Q", "brand": "McDonald's"}) == ("amenity=fast_food", 30)
    assert feature({"tourism": "museum", "wikidata": "Q"}) == ("tourism=museum", 55)


def test_an_airport_drawn_as_a_way_is_in_the_middle_of_its_ground(tmp_path):
    body = [node(1, 40.0, -74.0), node(2, 40.0, -73.96), node(3, 40.02, -73.96), node(4, 40.02, -74.0),
            way(9, [1, 2, 3, 4, 1], aeroway="aerodrome", name="Big Airport", iata="BIG")]
    path, out = tmp_path / "x.osm", tmp_path / "x.search.sqlite"
    path.write_text(f'<?xml version="1.0" encoding="UTF-8"?><osm version="0.6" generator="test">{"".join(body)}</osm>')
    subprocess.run([sys.executable, "-I", str(ROOT / "scripts/build_search_index.py"), str(path), str(out), "new-york"], check=True)
    lat, lon = sqlite3.connect(out).execute("SELECT lat_e7, lon_e7 FROM place WHERE kind = 3").fetchone()
    assert (round(lat / 1e7, 3), round(lon / 1e7, 3)) == (40.01, -73.98)
