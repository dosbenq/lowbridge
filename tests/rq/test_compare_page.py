"""LB-194: pure parts of scripts/rq/compare_page.py (no routers, no network, no real TomTom key)."""
import io
import json
import sqlite3
import sys
import urllib.error
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/rq"))
import compare_page as cp  # noqa: E402


def test_deep_links_only_carry_coordinates():
    o, d = (35.994, -78.8986), (35.9, -78.863)
    g, a = cp.google_maps_url(o, d), cp.apple_maps_url(o, d)
    assert g.startswith("https://www.google.com/maps/dir/?api=1&origin=35.994000,-78.898600&destination=35.900000,-78.863000")
    assert a == "https://maps.apple.com/?saddr=35.994000,-78.898600&daddr=35.900000,-78.863000&dirflg=d"


def test_time_flag_threshold_is_15_percent_either_way():
    assert cp.time_flag(600, 600) == {"off_pct": 0.0, "flag": False}
    assert cp.time_flag(690, 600)["flag"] is False       # +15.0% exactly: not more than 15
    assert cp.time_flag(691, 600)["flag"] is True
    assert cp.time_flag(500, 600) == {"off_pct": -16.7, "flag": True}
    assert cp.time_flag(0, 600) is None and cp.time_flag(600, None) is None


def test_parse_tomtom_documented_shape():
    j = {"routes": [{"summary": {"lengthInMeters": 13400, "travelTimeInSeconds": 900, "noTrafficTravelTimeInSeconds": 840},
                     "legs": [{"points": [{"latitude": 35.99, "longitude": -78.89}, {"latitude": 36.0, "longitude": -78.9}]},
                              {"points": [{"latitude": 36.1, "longitude": -78.95}]}]}]}
    r = cp.parse_tomtom(j)
    assert r["time_s"] == 900 and r["km"] == 13.4 and r["free_flow_s"] == 840
    assert r["line"] == [(-78.89, 35.99), (-78.9, 36.0), (-78.95, 36.1)]
    assert cp.parse_tomtom({"routes": []}) is None and cp.parse_tomtom({"error": "x"}) is None


def test_range_header():
    assert cp.range_of("bytes=0-15", 100) == (0, 15)
    assert cp.range_of("bytes=90-", 100) == (90, 99)
    assert cp.range_of("bytes=-10", 100) == (90, 99)
    assert cp.range_of("bytes=0-500", 100) == (0, 99)
    assert cp.range_of("bytes=200-300", 100) is None
    assert cp.range_of(None, 100) is None and cp.range_of("junk", 100) is None


def test_fts_query_and_search(tmp_path):
    assert cp.fts_query("Duke Univ.") == '"duke"* "univ"*'
    assert cp.fts_query("  ") is None
    db = tmp_path / "s.sqlite"
    con = sqlite3.connect(db)
    con.executescript("""
      CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER, name TEXT, context TEXT, detail TEXT, lat_e7 INTEGER, lon_e7 INTEGER,
        rank INTEGER, osm_type TEXT, osm_id INTEGER);
      CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61', prefix='2 3');
      INSERT INTO place VALUES (1,2,'Durham','Durham 27701','city',359940000,-788986000,90,'n',1),
                               (2,1,'Durham Street','Raleigh 27601','street',357800000,-786400000,10,'w',2);
      INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place;
    """)
    con.commit()
    con.close()
    r = cp.search_places(str(db), "durh")
    assert [p["name"] for p in r] == ["Durham", "Durham Street"]  # higher rank first
    assert r[0]["lat"] == pytest.approx(35.994) and r[0]["lon"] == pytest.approx(-78.8986)
    assert cp.search_places(str(db), "!!!") == []


def test_outliers_come_from_the_lb192_report():
    out = cp.load_outliers(ROOT / "results/rq/LB-192.md", ROOT / "results/rq/LB-192.csv")
    ids = [o["id"] for o in out]
    assert len(ids) == len(set(ids)) >= 90
    assert {"c018", "c228", "t455", "c096"} <= set(ids)
    assert {o["kind"] for o in out} == {"route", "mixed", "time"}
    t = next(o for o in out if o["id"] == "t455")
    assert t["mode"] == "truck" and 33 < t["o"][0] < 37 and -85 < t["o"][1] < -75


class FakeResp(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


def tomtom_with_key(monkeypatch, tmp_path, seen, responder):
    key = tmp_path / "k.key"
    key.write_text("SECRET-TEST-KEY\n")
    monkeypatch.setattr(cp, "KEY_FILE", key)

    def fake_urlopen(req, timeout=0):
        seen.append((req.full_url, dict(req.header_items())))
        return responder(req)
    monkeypatch.setattr(cp.urllib.request, "urlopen", fake_urlopen)
    return cp.TomTom()


GOOD = {"routes": [{"summary": {"lengthInMeters": 1000, "travelTimeInSeconds": 100},
                    "legs": [{"points": [{"latitude": 1, "longitude": 2}, {"latitude": 3, "longitude": 4}]}]}]}


def test_tomtom_pair_is_two_calls_traffic_false_then_true_and_counted(monkeypatch, tmp_path):
    seen = []
    tt = tomtom_with_key(monkeypatch, tmp_path, seen, lambda req: FakeResp(json.dumps(GOOD).encode()))
    res = tt.route_pair([35.994, -78.8986], [35.9, -78.863], None)
    assert tt.calls == 2 and len(seen) == 2
    assert "calculateRoute/35.994000,-78.898600:35.900000,-78.863000/json" in seen[0][0]
    assert "traffic=false" in seen[0][0] and "traffic=true" in seen[1][0]
    assert res["tomtom_off"][0]["time_s"] == 100 and res["tomtom_live"][1] is None


def test_tomtom_errors_never_contain_the_key(monkeypatch, tmp_path):
    seen = []

    def boom(req):
        raise urllib.error.HTTPError(req.full_url, 403, "no", {}, io.BytesIO(b'{"detailedError": {"message": "Forbidden"}}'))
    tt = tomtom_with_key(monkeypatch, tmp_path, seen, boom)
    tt.header_ok = True
    r, err = tt._call([1, 2], [3, 4], True)
    assert r is None and "SECRET-TEST-KEY" not in err and "key=" not in err
    assert tt.calls == 2 and tt.header_ok is False  # header tried, rejected, then the key parameter
    assert "Tomtom-api-key" in seen[0][1] and "key=SECRET-TEST-KEY" in seen[1][0]


def test_tomtom_is_off_without_the_flag():
    src = (ROOT / "scripts/rq/compare_page.py").read_text()
    assert 'ap.add_argument("--tomtom", action="store_true"' in src
    assert "self.tomtom = TomTom() if a.tomtom else None" in src


def test_tomtom_routes_are_attributed_on_the_map_and_in_the_table():
    html = (ROOT / "scripts/rq/compare_page_static/index.html").read_text()
    assert "attribution: '&copy; TomTom'" in html  # the TomTom route sources carry the attribution
    assert "k.startsWith('tomtom') ? {attribution" in html
    assert 'id="ttattr" hidden' in html and "$('ttattr').hidden" in html  # the note under the table
