"""Unit tests for the weird-route detectors (LB-193): each has a hand-built bad route on a hand-built graph, and a clean one."""
import pytest

from tests.rq.weird_routes import Ban, Edge, FakeGraph, check_allowlist, detect, with_options

MW, TR, PRI, RES, SVC = 0, 1, 2, 6, 8
LINK, HAS_R = 1 << 1, 1 << 8
ORIGIN, DEST = {"lat": 36.0, "lon": -79.0}, {"lat": 36.0, "lon": -78.9}   # about 9 km straight


def e(src, dst, length=500.0, rc=RES, **kw):
    return Edge(src, dst, length, rc, kw.pop("flags", 0), **kw)


def route(ids, dist=None, maneuvers=None, off=0.0):
    return {"edge_ids": ids, "start_offset_m": off, "distance_m": dist if dist is not None else 9000.0,
            "maneuvers": maneuvers or [{"type": "depart", "distance_before_m": 0}], "snapped_origin": ORIGIN, "snapped_destination": DEST}


def names(hits):
    return sorted({h.detector for h in hits})


REQ = {"origin": ORIGIN, "destination": DEST}


def test_clean_route_has_no_hits():
    g = FakeGraph({1: e(0, 1), 2: e(1, 2, rc=MW, ref="I 40"), 3: e(2, 3)})
    assert detect(route([1, 2, 3]), REQ, g) == []


def test_motorway_left_and_rejoined_within_2km():
    # I-40 mainline, exit onto a 600 m link and a 700 m frontage road, back on I-40
    g = FakeGraph({1: e(0, 1, 3000, MW, ref="I 40"), 2: e(1, 2, 300, MW, flags=LINK), 3: e(2, 3, 700, 3, name="Frontage Rd"),
                   4: e(3, 4, 300, MW, flags=LINK), 5: e(4, 5, 3000, MW, ref="I 40")})
    hits = detect(route([1, 2, 3, 4, 5]), REQ, g)
    assert names(hits) == ["motorway_hop"] and "1300 m" in hits[0].detail


def test_motorway_to_other_motorway_or_long_gap_is_fine():
    interchange = FakeGraph({1: e(0, 1, 3000, MW, ref="I 85"), 2: e(1, 2, 600, MW, flags=LINK), 3: e(2, 3, 3000, MW, ref="I 40")})
    assert detect(route([1, 2, 3]), REQ, interchange) == []
    long_gap = FakeGraph({1: e(0, 1, 3000, MW, ref="I 40"), 2: e(1, 2, 2500, 3), 3: e(2, 3, 3000, MW, ref="I 40")})
    assert detect(route([1, 2, 3]), REQ, long_gap) == []


def test_motorway_class_dip_and_short_interchange_stretch_are_not_hops():
    # same ref continues at a lower class for 21 m: still on the road
    dip = FakeGraph({1: e(0, 1, 3000, TR, ref="NC 24"), 2: e(1, 2, 21, PRI, ref="NC 24"), 3: e(2, 3, 3000, TR, ref="NC 24")})
    assert detect(route([1, 2, 3]), REQ, dip) == []
    # ramps with only 211 m of the freeway between them: passing through an interchange
    inter = FakeGraph({1: e(0, 1, 3000, MW, ref="I 85"), 2: e(1, 2, 244, MW, flags=LINK), 3: e(2, 3, 211, MW, ref="I 85"),
                       4: e(3, 4, 344, MW, flags=LINK)})
    assert detect(route([1, 2, 3, 4]), REQ, inter) == []


def test_motorway_tiny_gap_is_a_tagging_seam():
    g = FakeGraph({1: e(0, 1, 3000, MW, ref="I 40"), 2: e(1, 2, 40, 3, name="Seam Rd"), 3: e(2, 3, 3000, MW, ref="I 40")})
    assert detect(route([1, 2, 3]), REQ, g) == []


def test_u_turn_maneuver_not_at_start():
    g = FakeGraph({1: e(0, 1), 2: e(1, 2), 3: e(2, 3)})
    ms = [{"type": "depart", "distance_before_m": 0}, {"type": "turn", "modifier": "left", "distance_before_m": 400},
          {"type": "u_turn", "modifier": "uturn", "distance_before_m": 900, "instruction": "Make a U-turn"}]
    assert names(detect(route([1, 2, 3], maneuvers=ms), REQ, g)) == ["u_turn"]


def test_u_turn_at_start_is_allowed_and_reversal_mid_route_is_not():
    start = [{"type": "depart", "distance_before_m": 0}, {"type": "u_turn", "modifier": "uturn", "distance_before_m": 20}]
    g = FakeGraph({1: e(0, 1, 30), 2: e(1, 0, 30), 3: e(0, 5)})
    assert detect(route([1, 2, 3], maneuvers=start), REQ, g) == []   # reversal 30 m in, inside the start window
    # drive 0->1->2 then straight back 2->1: the same road reversed 1 km in
    g = FakeGraph({1: e(0, 1, 500), 2: e(1, 2, 500), 3: e(2, 1, 500), 4: e(1, 9, 500)})
    hits = detect(route([1, 2, 3, 4]), REQ, g)
    assert names(hits) == ["u_turn"] and hits[0].edge_index == 2


def test_service_edges_in_the_middle():
    ok = FakeGraph({1: e(0, 1, 80, SVC), 2: e(1, 2), 3: e(2, 3, 60, SVC)})
    assert detect(route([1, 2, 3]), REQ, ok) == []   # parking aisle at each end: fine
    bad = FakeGraph({1: e(0, 1), 2: e(1, 2, 120, SVC), 3: e(2, 3, 120, SVC), 4: e(3, 4)})
    hits = detect(route([1, 2, 3, 4]), REQ, bad)
    assert names(hits) == ["service_edges"] and "2 service" in hits[0].detail


def test_detour_ratio():
    g = FakeGraph({1: e(0, 1)})
    assert names(detect(route([1], dist=31000), REQ, g)) == ["detour_ratio"]      # 31 km for 8.9 km straight
    assert detect(route([1], dist=20000), REQ, g) == []                             # 2.2x is fine
    short = {"origin": ORIGIN, "destination": {"lat": 36.0, "lon": -78.9955}}       # about 0.4 km straight: ratio not checked
    r = route([1], dist=3000)
    r["snapped_destination"] = short["destination"]
    assert detect(r, short, g) == []


def test_banned_turn():
    g = FakeGraph({1: e(0, 1), 2: e(1, 2), 3: e(2, 3)}, bans=[Ban((1, 2))])
    hits = detect(route([1, 2, 3]), REQ, g)
    assert names(hits) == ["banned"] and "banned turn" in hits[0].detail
    # hgv-only ban does not apply to a car; a conditional one is not evaluated
    g2 = FakeGraph({1: e(0, 1), 2: e(1, 2)}, bans=[Ban((1, 2), applies_to=1), Ban((1, 2), conditional=True)])
    assert detect(route([1, 2]), REQ, g2) == []
    truck = dict(REQ, vehicle={"hgv": True, "height_m": 4.0, "weight_kg": 9000, "width_m": 2.5, "length_m": 9})
    assert names(detect(route([1, 2]), truck, g2)) == ["banned"]
    # via-way ban over three edges
    g3 = FakeGraph({1: e(0, 1), 2: e(1, 2), 3: e(2, 3)}, bans=[Ban((1, 2, 3))])
    assert names(detect(route([1, 2, 3]), REQ, g3)) == ["banned"] and detect(route([1, 2]), REQ, g3) == []


def test_vehicle_restricted_edge():
    low = e(1, 2, flags=HAS_R, maxheight_cm=300, name="Low Bridge")
    g = FakeGraph({1: e(0, 1), 2: low, 3: e(2, 3)})
    truck = dict(REQ, vehicle={"hgv": True, "height_m": 4.0, "weight_kg": 9000, "width_m": 2.5, "length_m": 9})
    hits = detect(route([1, 2, 3]), truck, g)
    assert names(hits) == ["banned"] and "Low Bridge" in hits[0].detail
    assert detect(route([1, 2, 3]), REQ, g) == []                                    # a car with no vehicle: not checked
    assert detect(route([1, 2, 3]), dict(REQ, vehicle={"height_m": 2.0, "hgv": True, "weight_kg": 1, "width_m": 2, "length_m": 5}), g) == []
    nohgv = FakeGraph({1: e(0, 1), 2: e(1, 2, flags=HAS_R, access=1), 3: e(2, 3)})
    assert names(detect(route([1, 2, 3]), truck, nohgv)) == ["banned"]
    assert detect(route([1, 2, 3]), dict(REQ, vehicle={"hgv": False}), nohgv) == []


def test_destination_only_road_mid_route():
    g = FakeGraph({1: e(0, 1, flags=HAS_R, access=4), 2: e(1, 2), 3: e(2, 3, flags=HAS_R, access=4), 4: e(3, 4), 5: e(4, 5, flags=HAS_R, access=4)})
    hits = detect(route([1, 2, 3, 4, 5]), REQ, g)
    assert [h.edge_index for h in hits] == [2]       # the first and last runs are the allowed origin / destination areas


@pytest.mark.parametrize("ids", [[1], [1, 2]])
def test_no_edge_ids_only_response_level_checks(ids):
    r = route(ids, dist=40000)
    del r["edge_ids"]
    assert names(detect(r, REQ, FakeGraph({}))) == ["detour_ratio"]


ALLOW = [{"trip": "a", "detector": "u_turn", "reason": "x"}, {"trip": "b", "detector": "service_edges", "reason": "y"},
         {"trip": "not run", "detector": "u_turn", "reason": "z"}]


def test_allowlisted_hit_passes_and_other_hit_fails():
    res = [{"name": "a", "status": "ok", "hits": [{"detector": "u_turn"}]},
           {"name": "b", "status": "ok", "hits": [{"detector": "service_edges"}, {"detector": "motorway_hop"}]}]
    bad, stale = check_allowlist(res, ALLOW)
    assert [(r["name"], [h["detector"] for h in live]) for r, live in bad] == [("b", ["motorway_hop"])]
    assert stale == []


def test_allowlist_entry_that_no_longer_hits_is_stale():
    # Trip "a" was routed and is clean now: its entry must fail the run. "b" errored and "not run" is not in this run: ignored.
    res = [{"name": "a", "status": "ok", "hits": []}, {"name": "b", "status": "no_route", "hits": []}]
    bad, stale = check_allowlist(res, ALLOW)
    assert bad == [] and [x["trip"] for x in stale] == ["a"]


def test_stale_entry_makes_the_cli_fail(tmp_path, monkeypatch):
    import json

    from tests.rq import weird_routes as w
    trips, allow = tmp_path / "t.json", tmp_path / "a.json"
    trips.write_text(json.dumps([{"name": "a", "request": {"origin": ORIGIN, "destination": DEST}}]))
    allow.write_text(json.dumps(ALLOW[:1]))
    monkeypatch.setattr(w, "run_trips", lambda g, t, exe, jobs: [{"name": "a", "status": "ok", "hits": []}])
    assert w.main(["--graph", "g", "--trips", str(trips), "--bin", "x", "--allowlist", str(allow)]) == 1
    assert w.main(["--graph", "g", "--trips", str(trips), "--bin", "x", "--allowlist", str(allow), "--report-only"]) == 0


def test_options_are_merged_into_requests():
    trips = [{"name": "a", "request": {"origin": ORIGIN, "destination": DEST, "options": {"units": "metric"}}},
             {"name": "b", "request": {"origin": ORIGIN, "destination": DEST}}]
    out = with_options(trips, {"intersection_costs": True, "units": "imperial"})
    assert out[0]["request"]["options"] == {"intersection_costs": True, "units": "metric"}
    assert out[1]["request"]["options"] == {"intersection_costs": True, "units": "imperial"}
    assert "options" not in trips[1]["request"]   # inputs untouched
