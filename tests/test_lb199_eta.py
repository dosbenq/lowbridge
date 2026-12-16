"""LB-199: scripts/lb199/eta.py without network or a real key: cache lifetime, budget, trip choice, aggregates only."""
import io
import sys
import urllib.error
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/lb199"))
import eta  # noqa: E402

FAKE_KEY = "fake-key-for-tests-456"


def test_max_age():
    assert eta.max_age("public, max-age=60") == 60
    assert eta.max_age("max-age = 30") == 30
    assert eta.max_age(None) == 0
    assert eta.max_age("no-store, max-age=60") == 0
    assert eta.max_age("no-cache") == 0


def test_tile_cache_never_outlives_max_age():
    now = [1000.0]
    calls = []
    cc = ["max-age=60"]

    def fetch(tile):
        calls.append(tile)
        return b"tile", cc[0]
    c = eta.TileCache(fetch, clock=lambda: now[0])
    c.get((12, 1, 2)); now[0] += 59; c.get((12, 1, 2))
    assert len(calls) == 1 and c.hits == 1
    now[0] += 2; c.get((12, 1, 2))
    assert len(calls) == 2
    cc[0] = "no-store"; now[0] += 61; c.get((12, 1, 2))
    assert c.mem == {}


def test_budget_stops_at_cap_and_story_total(tmp_path, monkeypatch):
    monkeypatch.setattr(eta, "CALLS", tmp_path / "calls.json")
    monkeypatch.setattr(eta, "OUT", tmp_path)
    b = eta.Budget({"tiles": 0, "routing": 0, "runs": []}, cap=2)
    b.take("tiles"); b.take("routing")
    with pytest.raises(eta.tt.BudgetExhausted):
        b.take("tiles")
    b2 = eta.Budget({"tiles": eta.STORY_BUDGET, "routing": 0, "runs": []}, cap=100)
    with pytest.raises(eta.tt.BudgetExhausted):
        b2.take("tiles")


def test_tile_error_never_names_the_key(tmp_path, monkeypatch):
    monkeypatch.setattr(eta, "CALLS", tmp_path / "calls.json")
    monkeypatch.setattr(eta, "OUT", tmp_path)

    def opener(req, timeout):
        assert req.get_header("Tomtom-api-key") == FAKE_KEY and FAKE_KEY not in req.full_url
        raise urllib.error.HTTPError(req.full_url, 403, "Forbidden " + FAKE_KEY, {}, io.BytesIO())
    f = eta.tile_fetcher(FAKE_KEY, eta.Budget({"tiles": 0, "routing": 0, "runs": []}, cap=5), opener=opener)
    with pytest.raises(RuntimeError) as e:
        f((12, 1, 2))
    assert FAKE_KEY not in str(e.value) and "403" in str(e.value)


def test_twenty_durham_raleigh_car_trips():
    t = eta.pick_trips()
    assert len(t) == 20 and all(x["mode"] == "car" for x in t)
    assert {x["stratum"] for x in t} == {"city", "suburban", "highway"}


def test_aggregate_is_aggregates_only():
    rows = [{"ours_typical_s": 600, "ours_live_s": 660, "tt_live_s": 700, "tt_free_s": 620, "tiles": 3, "match_rate": 1.0,
             "covered": 0.5, "overlay_ms": 50, "changed": False},
            {"ours_typical_s": 1200, "ours_live_s": 1300, "tt_live_s": 1250, "tt_free_s": 1150, "tiles": 5, "match_rate": 0.99,
             "covered": 0.6, "overlay_ms": 70, "changed": True},
            {"ours_typical_s": 300, "ours_live_s": 300, "tt_live_s": 330, "tt_free_s": 310, "tiles": 2, "match_rate": 1.0,
             "covered": 0.2, "overlay_ms": 30, "changed": False}]
    a = eta.aggregate(rows)
    assert a["compared"] == 3 and a["route_changed_by_traffic"] == 1
    assert a["live_vs_tomtom_live"]["within_10pct"] == 3
    flat = repr(a)
    for r in rows:  # no per-trip value is echoed
        assert str(r["tt_live_s"]) not in flat.replace("tomtom_total", "")
