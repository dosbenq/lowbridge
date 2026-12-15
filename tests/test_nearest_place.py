import importlib.util
import math
from pathlib import Path

spec = importlib.util.spec_from_file_location("nearest_place", Path(__file__).parent.parent / "scripts" / "nearest_place.py")
np_ = importlib.util.module_from_spec(spec)
spec.loader.exec_module(np_)

KM_PER_DEG = 111.195


def km(lat, lon, la, lo):
    return math.sqrt(np_.dist2(lat, lon, la, lo)) * KM_PER_DEG


def test_distance_scales_longitude_by_row_latitude():
    for lat in (10, 35, 55):
        assert math.isclose(km(lat, 0, lat, 0.1), 0.1 * math.cos(math.radians(lat)) * KM_PER_DEG, rel_tol=1e-9)
    # 0.1 deg of longitude: ~10.95 km at 10 N, ~9.1 km at 35 N, ~6.4 km at 55 N
    assert km(10, 0, 10, 0.1) > km(35, 0, 35, 0.1) > km(55, 0, 55, 0.1)
    assert math.isclose(km(55, 0, 55, 0.1), 6.38, abs_tol=0.05)
    assert math.isclose(km(10, 0, 10, 0.1), 10.95, abs_tol=0.05)


def test_latitude_distance_unchanged():
    assert math.isclose(km(55, 5, 55.1, 5), 0.1 * KM_PER_DEG, rel_tol=1e-9)


def _settle(*places):
    g = {}
    for nm, la, lo in places:
        g.setdefault(np_.scell(la, lo), []).append((nm, la, lo))
    return g


def test_nearest_place_range_depends_on_latitude():
    # a village 0.2 deg of longitude east: ~21.9 km at 10 N (out of range), ~12.8 km at 55 N (in range), ~18 km at 35 N
    for lat, want in ((10, ""), (35, ""), (55, "Eastville")):
        assert np_.nearest_place(_settle(("Eastville", lat, 0.2)), lat, 0.0) == want
    # 0.17 deg east: 15.5 km at 35 N and 10.7 km at 55 N are in range (limit 16.7 km); 18.6 km at 10 N is out
    for lat, want in ((10, ""), (35, "Eastville"), (55, "Eastville")):
        assert np_.nearest_place(_settle(("Eastville", lat, 0.17)), lat, 0.0) == want


def test_nearest_place_picks_closest_by_scaled_distance():
    lat = 55.0   # 0.10 deg east is ~6.4 km; 0.08 deg north is ~8.9 km
    s = _settle(("North", lat + 0.08, 0.0), ("East", lat, 0.10))
    assert np_.nearest_place(s, lat, 0.0) == "East"
    assert np_.nearest_place({}, lat, 0.0) == ""
