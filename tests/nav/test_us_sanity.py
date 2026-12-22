"""NAV-7: the parsers, detectors and sampler of scripts/nav/us_sanity.py on hand-made rows (no cells, no engine)."""
import random
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "nav"))
import us_sanity as U  # noqa: E402


@pytest.mark.parametrize("v,m", [("4.2", 4.2), ("4.2 m", 4.2), ("13'6\"", 4.1148), ("13' 6\"", 4.1148), ("12'", 3.6576), ("default", None), ("none", None), (None, None)])
def test_parse_length(v, m):
    r = U.parse_length_m(v)
    assert (r is None) if m is None else abs(r - m) < 1e-3


@pytest.mark.parametrize("v,kg", [("7.5", 7500), ("7.5 t", 7500), ("7500 kg", 7500), ("20 lbs", 9.07), ("10 st", 9071.8), ("none", None)])
def test_parse_weight(v, kg):
    r = U.parse_weight_kg(v)
    assert (r is None) if kg is None else abs(r - kg) < 1


def test_way_violations():
    T = U.TRUCK
    assert U.way_violations({"maxheight": "13'6\""}, T) == []       # 4.1148 m clears a 4.11 m truck
    assert U.way_violations({"maxheight": "12'4\""}, T)             # Gregson Street, 3.76 m
    assert U.way_violations({"maxweight": "10"}, T) and not U.way_violations({"maxweight": "40"}, T)
    assert U.way_violations({"hgv": "no"}, T) and not U.way_violations({"hgv": "no"}, None)
    assert U.way_violations({"access": "private"}, None)
    assert not U.way_violations({"access": "private", "motor_vehicle": "yes"}, None)
    assert not U.way_violations({"maxheight": "default"}, T)


def row(edges, **kw):
    r = {"status": "ok", "distance_m": sum(e[4] for e in edges), "duration_s": sum(e[4] for e in edges) / 20, "snap_o": [35.0, -80.0], "snap_d": [35.1, -80.0],
         "edges": edges, "maneuvers": [], "features": []}
    r.update(kw)
    return r


TRIP = {"id": "t", "stratum": "rural", "mode": "car", "origin": {"lat": 35.0, "lon": -80.0}, "destination": {"lat": 35.1, "lon": -80.0}, "expect": "route"}


def kinds(flags):
    return {f["kind"] for f in flags}


def test_clean_route_has_no_flags():
    edges = [[i + 1, i + 1, i + 2, 5, 1000, 0] for i in range(11)]
    assert U.detect(TRIP, row(edges), {}, None) == []


def test_u_turn_and_loop():
    edges = [[1, 1, 2, 5, 1000, 0], [2, 2, 3, 5, 1000, 0], [2, 3, 2, 5, 1000, 0], [3, 2, 4, 5, 1000, 0]] + [[9, 4, 5, 5, 1000, 0]]
    k = kinds(U.detect(TRIP, row(edges), {}, None))
    assert "u_turn" in k
    edges = [[1, 1, 2, 5, 500, 0], [2, 2, 3, 5, 500, 0], [3, 3, 4, 5, 500, 0], [2, 2, 3, 5, 500, 0], [4, 3, 5, 5, 500, 0], [5, 5, 6, 5, 500, 0]]
    assert "repeated_edge" in kinds(U.detect(TRIP, row(edges), {}, None))


def test_start_u_turn_is_not_flagged():
    edges = [[1, 1, 2, 5, 40, 0], [1, 2, 1, 5, 40, 0], [2, 1, 3, 5, 5000, 0]]
    assert "u_turn" not in kinds(U.detect(TRIP, row(edges), {}, None))


def test_detour_and_ferry():
    edges = [[i, i, i + 1, 5, 1000, 0] for i in range(40)]
    assert "detour" in kinds(U.detect(TRIP, row(edges), {}, None))        # 40 km for 11 km straight
    edges[10][5] = 16
    k = kinds(U.detect(TRIP, row(edges), {}, None))
    assert "detour_ferry" in k and "detour" not in k


def test_no_route_and_expectations():
    err = {"status": "error", "error": "no_route", "message": "x", "wall_s": 1}
    assert kinds(U.detect(TRIP, err, {}, None)) == {"no_route"}
    assert kinds(U.detect(dict(TRIP, expect="no_connection"), err, {}, None)) == set()
    assert kinds(U.detect(dict(TRIP, expect="no_connection"), dict(err, wall_s=60), {}, None)) == {"no_connection_slow"}
    ok = row([[i, i, i + 1, 5, 1000, 0] for i in range(12)])
    assert "unexpected_route" in kinds(U.detect(dict(TRIP, expect="no_connection"), ok, {}, None))
    assert "timeout" in kinds(U.detect(TRIP, {"status": "error", "error": "timeout"}, {}, None))


def test_restriction_against_osm_table_ignores_the_ends():
    edges = [[10 + i, i, i + 1, 5, 1000, 0] for i in range(12)]
    table = {15: {"maxheight": "3.0"}, 10: {"maxheight": "3.0"}}       # way 10 is the first 1 km edge: its midpoint is 500 m in, so it counts
    truck = dict(TRIP, mode="truck")
    f = U.detect(truck, row(edges), table, U.TRUCK)
    assert [x["detail"] for x in f if x["kind"] == "restriction"]
    assert not [x for x in U.detect(TRIP, row(edges), table, None) if x["kind"] == "restriction"]
    short = [[10, 0, 1, 5, 200, 0], [11, 1, 2, 5, 9000, 0]]
    assert "restriction" not in kinds(U.detect(dict(truck, destination={"lat": 35.08, "lon": -80.0}), row(short, snap_d=[35.08, -80.0]), {10: {"maxheight": "3.0"}}, U.TRUCK))


def test_snap_far_and_self_report():
    edges = [[i, i, i + 1, 5, 1000, 0] for i in range(12)]
    assert "snap_far" in kinds(U.detect(TRIP, row(edges, snap_o=[35.01, -80.0]), {}, None))
    feats = [{"type": "maxheight", "value": 3.5, "way": 4}]
    assert "restriction_selfreport" in kinds(U.detect(dict(TRIP, mode="truck"), row(edges, features=feats), {}, U.TRUCK))


def synthetic_pools(rng):
    pools = {}
    for i, s in enumerate(U.STATES):
        la, lo = 30 + (i % 10) * 1.6, -120 + (i // 10) * 11 + (i % 7)
        samples = {b: [[1000 * i + j, la + rng.uniform(-.5, .5), lo + rng.uniform(-.5, .5), 0] for j in range(150)] for b in ("major", "mid", "minor")}
        pools[s] = {"samples": samples, "edge": [], "ferry": [], "limits": []}
    return pools


def test_sampler_is_seeded_and_labels_expectations():
    pools = synthetic_pools(random.Random(1))
    a, b = U.make_trips(pools, seed=5, truck_n=10), U.make_trips(pools, seed=5, truck_n=10)
    assert a == b and len(a) > 200
    assert all(t["expect"] == "route" for t in a)
    pools["alaska"]["samples"]["minor"][0][-1] = 3
    c, short = U.check_coverage(a)
    assert not short or set(short) <= set(U.STATES)


def test_coverage_reports_short_states():
    trips = [{"origin_state": "texas", "dest_state": "ohio"}] * 6
    _, short = U.check_coverage(trips)
    assert "texas" not in short and "ohio" not in short and "iowa" in short
