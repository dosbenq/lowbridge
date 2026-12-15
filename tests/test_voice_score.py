"""Tests for the spoken trip request test set (LB-060) and its scoring script."""

import importlib.util
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).parent.parent
spec = importlib.util.spec_from_file_location("voice_score", ROOT / "scripts" / "voice" / "score.py")
sc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sc)

REQUESTS = ROOT / "tests" / "voice" / "requests.jsonl"
OUTPUTS = ROOT / "tests" / "voice" / "outputs"


@pytest.fixture(scope="module")
def cases():
    return sc.load_jsonl(REQUESTS)


def report(cases, name, **kw):
    return sc.score(cases, sc.load_jsonl(OUTPUTS / name, strict=False), **kw)


# ---- the test set itself

def test_sixty_unique_cases(cases):
    assert len(cases) == 60
    assert len({c["id"] for c in cases}) == 60


def test_every_expected_value_is_schema_valid(cases):
    for c in cases:
        ctx = c["context"]
        if ctx is None:
            assert not sc.validate_request(c["expected"]), c["id"]
        else:
            assert not sc.validate_request(ctx), c["id"]
            assert not sc.validate_edit(c["expected"], ctx), c["id"]
            assert sc.apply_edit(ctx, c["expected"]) == sc.canon_request(c["expected_result"]), c["id"]
            assert not sc.validate_request(c["expected_result"]), c["id"]


def test_coverage(cases):
    tags = {}
    for c in cases:
        for t in c["tags"]:
            tags[t] = tags.get(t, 0) + 1
    for need, n in {
        "single": 6, "brand": 7, "category": 8, "fuel_range": 6, "arrive_by": 5, "avoid": 6,
        "edit": 10, "impossible_deadline": 3, "misheard": 6, "vehicle": 3,
    }.items():
        assert tags.get(need, 0) >= n, (need, tags.get(need))
    # every enum value of the schema is exercised at least once
    used = set()
    for c in cases:
        e = c["expected"]
        used.update(e.get("avoid", []) + e.get("add_avoid", []) + e.get("remove_avoid", []))
        for s in e.get("stops", []) + e.get("add_stops", []):
            used.update([s["kind"], s["where"], s.get("before") or "-"])
    assert {"tolls", "highways", "ferries", "brand", "category", "near_destination", "destination"} <= used


def test_edits_carry_context_and_requests_do_not(cases):
    edits = [c for c in cases if c["context"] is not None]
    assert len(edits) == 10
    assert all("expected_result" in c for c in edits)
    assert all("expected_result" not in c for c in cases if c["context"] is None)


def test_texts_are_spoken_style(cases):
    fillers = ("um", "uh", "like", "you know", "i mean", "no wait", "the, the")
    assert sum(any(f in c["text"].lower() for f in fillers) for c in cases) >= 25


def test_no_local_paths_in_the_set():
    assert "/" + "Users/" not in REQUESTS.read_text()


# ---- validation and canonical form

def test_validate_request_rejects_bad_values():
    ok = {"destination": {"query": "Cary"}}
    assert not sc.validate_request(ok)
    for bad in (
        {"destination": {"query": ""}},
        {"destination": {"query": "Cary"}, "avoid": ["toll"]},
        {"destination": {"query": "Cary"}, "avoid": ["tolls", "tolls"]},
        {"destination": {"query": "Cary"}, "arrive_by": "25:00"},
        {"destination": {"query": "Cary"}, "arrive_by": "20:00", "arrive_in_min": 5},
        {"destination": {"query": "Cary"}, "stops": [{"kind": "category", "query": "gas", "where": "on_the_way"}]},
        {"destination": {"query": "Cary"}, "stops": [{"kind": "brand", "query": "Shell"}] * 5},
        {"destination": {"query": "Cary"}, "fuel_range_mi": True},
        {"destination": {"query": "Cary"}, "extra": 1},
    ):
        assert sc.validate_request(bad), bad


def test_defaults_make_omitted_null_and_default_equal():
    a = sc.canon_request({"destination": {"query": "Cary"}})
    b = sc.canon_request({"destination": {"query": "Cary", "kind": "place"}, "stops": [], "avoid": [],
                          "order": "best", "day": "today", "arrive_by": None})
    assert a == b


def test_apply_edit_rules():
    ctx = {"destination": {"query": "A"}, "arrive_by": "20:00", "avoid": ["tolls"],
           "stops": [{"kind": "brand", "query": "X", "where": "on_the_way"},
                     {"kind": "brand", "query": "Y", "where": "on_the_way"}]}
    r = sc.apply_edit(ctx, {"remove_stops": [0], "arrive_in_min": 30, "remove_avoid": ["tolls"],
                            "add_avoid": ["ferries"]})
    assert [s["query"] for s in r["stops"]] == ["Y"]
    assert r["arrive_by"] is None and r["arrive_in_min"] == 30
    assert r["avoid"] == ["ferries"]
    assert sc.validate_edit({"remove_stops": [2]}, ctx)
    assert sc.validate_edit({"arrive_by": "20:00", "clear": ["arrive_by"]})


# ---- comparisons

def test_query_normalization():
    assert sc.norm_text("The Streets at Southpoint!") == sc.norm_text("streets  at southpoint")
    assert sc.norm_text("Dunkin'") == "dunkin"
    assert sc.norm_text("Café") == "cafe"


def test_time_tolerance():
    assert sc.Cmp(True, 5).time("19:30", "19:34")
    assert not sc.Cmp(True, 5).time("19:30", "19:36")
    assert not sc.Cmp(False).time("19:30", "19:31")
    assert sc.Cmp(True, 0).time("19:30", "19:30")


def test_stops_are_order_sensitive():
    a = sc.canon_request({"stops": [{"kind": "brand", "query": "A", "where": "on_the_way"},
                                    {"kind": "brand", "query": "B", "where": "on_the_way"}]})["stops"]
    for normalized in (False, True):
        assert sc.Cmp(normalized).field("stops", a, a)
        assert not sc.Cmp(normalized).field("stops", a, a[::-1])


def test_avoid_is_a_set():
    a = sc.canon_request({"avoid": ["tolls", "highways"]})["avoid"]
    b = sc.canon_request({"avoid": ["highways", "tolls"]})["avoid"]
    assert a == b


# ---- scoring files

def test_perfect_output_scores_100(cases):
    r = report(cases, "perfect.jsonl")
    assert r["missing_or_malformed"] == 0
    o = r["overall"]
    assert o["field_accuracy_exact"] == o["field_accuracy_normalized"] == 1.0
    assert o["whole_exact"] == o["whole_normalized"] == 1.0
    assert r["request"]["cases"] == 50 and r["edit"]["cases"] == 10


def test_partly_wrong_output(cases):
    r = report(cases, "partly_wrong.jsonl")
    req, edit = r["request"], r["edit"]
    # vr-001 (case only), vr-024 (corrected name) and vr-030 (3 min off) pass when normalized
    assert req["whole_normalized"] - req["whole_exact"] == pytest.approx(3 / 50, abs=1e-3)
    assert req["whole_exact"] == pytest.approx(41 / 50, abs=1e-3)   # 8 damaged outputs plus 1 malformed (vr-016)
    assert req["malformed"] == 1
    assert req["fields"]["arrive_by"]["exact"] < req["fields"]["arrive_by"]["normalized"] == 1.0
    assert req["fields"]["day"]["exact"] == 0.0
    assert req["fields"]["avoid"]["exact"] == pytest.approx(6 / 7, abs=1e-3)
    assert req["fields"]["vehicle"]["exact"] == pytest.approx(2 / 3, abs=1e-3)
    assert edit["fields"]["remove_stops"]["exact"] == pytest.approx(3 / 4, abs=1e-3)
    assert edit["whole_exact"] == pytest.approx(0.9, abs=1e-3)
    assert r["overall"]["field_accuracy_exact"] < r["overall"]["field_accuracy_normalized"] < 1.0


def test_malformed_output(cases):
    r = report(cases, "malformed.jsonl")
    assert r["unusable_lines"] == 1          # the line that is not JSON
    assert r["duplicate_ids"] == 1
    assert r["unknown_ids"] == ["vr-999"]
    problems = {p["id"]: p["problem"] for p in r["problems"]}
    assert "not an object" in problems["vr-003"]
    assert "avoid[0]" in problems["vr-004"]
    assert "HH:MM" in problems["vr-005"]
    assert "unknown field" in problems["vr-006"]
    assert problems["vr-007"] == "no output field"
    assert problems["vr-008"] == "missing"
    assert "outside the previous stops" in problems["vr-051"]
    # only vr-001 (last duplicate) and vr-002 (output given as a JSON string) are right
    assert r["overall"]["whole_exact"] == pytest.approx(2 / 60, abs=1e-3)
    assert r["request"]["malformed"] == 48 and r["edit"]["malformed"] == 10


def test_cli_exit_code_gate(tmp_path, capsys):
    perfect = str(OUTPUTS / "perfect.jsonl")
    assert sc.main([perfect, "--min-field-accuracy", "0.9"]) == 0
    assert sc.main([str(OUTPUTS / "malformed.jsonl"), "--min-field-accuracy", "0.9"]) == 1
    capsys.readouterr()
    sc.main([perfect, "--json"])
    assert json.loads(capsys.readouterr().out)["overall"]["whole_exact"] == 1.0


# ---- review follow-ups

def test_doc_example_is_vr_024_verbatim(cases):
    """vr-024 expects exactly the JSON of the decision doc's example."""
    doc = {
        "destination": {"query": "South Point Mall"},
        "stops": [
            {"kind": "brand", "query": "Starbucks", "where": "on_the_way", "before": "destination"},
            {"kind": "category", "query": "fuel", "where": "on_the_way"},
        ],
        "arrive_by": "20:00",
        "fuel_range_mi": 40,
        "order": "best",
        "avoid": [],
    }
    assert next(c for c in cases if c["id"] == "vr-024")["expected"] == doc
    text = (ROOT / "docs" / "interfaces" / "trip_request.md").read_text()
    assert '"stops": [' in text and '"before": "destination"' in text and '"fuel_range_mi": 40' in text


def test_edit_with_restated_fields_still_scores_right(cases):
    c = next(c for c in cases if c["id"] == "vr-051")          # "actually skip the coffee"
    chatty = {"remove_stops": [0], "order": "best", "day": "today", "arrive_by": "20:00",
              "destination": {"query": "The Streets at Southpoint"}, "fuel_range_mi": 40}
    r = sc.score([c], [{"id": "vr-051", "output": chatty}])
    assert r["edit"]["whole_exact"] == 1.0
    assert r["overall"]["field_accuracy_exact"] == 1.0
    wrong = sc.score([c], [{"id": "vr-051", "output": {"remove_stops": [1]}}])
    assert wrong["edit"]["whole_exact"] == 0.0


def test_order_is_ignored_below_two_stops():
    assert sc.canon_request({"destination": {"query": "A"}, "order": "given"})["order"] == "best"
    one = {"kind": "brand", "query": "X", "where": "on_the_way"}
    assert sc.canon_request({"stops": [one], "order": "given"})["order"] == "best"
    assert sc.canon_request({"stops": [one, one], "order": "given"})["order"] == "given"


def test_category_destination_must_use_the_category_list():
    assert not sc.validate_request({"destination": {"query": "hospital", "kind": "category"}})
    assert sc.validate_request({"destination": {"query": "emergency room", "kind": "category"}})
    assert sc.validate_edit({"destination": {"query": "gas", "kind": "category"}})
