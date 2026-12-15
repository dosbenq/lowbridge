"""LB-192: the committed 500-trip set keeps its shape (LB-193 and later stories reuse it), and compare.py's helpers work."""
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
DOC = json.loads((ROOT / "tests/rq/trips500.json").read_text())


def test_trip_set_shape():
    trips = DOC["trips"]
    assert len(trips) == 500 and len({t["id"] for t in trips}) == 500
    cars = [t for t in trips if t["mode"] == "car"]
    assert len(cars) == 450 and len(trips) - len(cars) == 50
    assert {t["stratum"] for t in trips} == {"city", "suburban", "highway", "cross_state"}
    for t in trips:
        for k in ("origin", "destination"):
            assert 33.5 < t[k]["lat"] < 37 and -85 < t[k]["lon"] < -75
    assert DOC["truck_profile"]["hgv"] and DOC["seed"] == 192


def test_compare_helpers():
    pytest.importorskip("shapely")
    pytest.importorskip("pyproj")
    import sys
    sys.path.insert(0, str(ROOT / "scripts/rq"))
    import compare
    line = compare.decode_polyline6("_p~iF~ps|U_ulLnnqC")  # the textbook example, read as precision 6: just checks decoding runs
    assert len(line) == 2
    a = [(-78.9, 35.9), (-78.8, 35.9)]
    assert compare.overlap(a, a) == pytest.approx(1.0)
    assert compare.overlap(a, [(-78.9, 35.9005), (-78.8, 35.9005)]) == pytest.approx(0.0)  # about 55 m away
    assert compare.overlap(a, [(-78.9, 35.9001), (-78.8, 35.9001)]) == pytest.approx(1.0)  # about 11 m away
