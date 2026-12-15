"""StopCategories (app/Search, LB-062) is the source of truth for stop category ids (I-168).

The trip request doc's enum, score.py's CATEGORIES and every category in the voice test set and its
sample outputs must equal / be drawn from the ids of the Swift table, read here straight from the source."""

import importlib.util
import json
import re
from pathlib import Path

ROOT = Path(__file__).parent.parent
SWIFT = ROOT / "app/Search/Sources/LowbridgeSearch/StopCategories.swift"
DOC = ROOT / "docs/interfaces/trip_request.md"
VOICE = ROOT / "tests/voice"

spec = importlib.util.spec_from_file_location("voice_score", ROOT / "scripts/voice/score.py")
sc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sc)


def swift_ids():
    return re.findall(r'^\s*c\("([a-z_]+)",', SWIFT.read_text(), re.M)


def doc_ids():
    section = DOC.read_text().split("### Categories", 1)[1].split("### ", 1)[0]
    return re.findall(r"^\| `([a-z_]+)` \|", section, re.M)


def category_queries(obj):
    for stop in (obj or {}).get("stops", []):
        if stop.get("kind") == "category":
            yield stop["query"]


def test_swift_table_is_parsed():
    ids = swift_ids()
    assert len(ids) >= 18 and len(set(ids)) == len(ids)
    assert {"fuel", "atm", "parking", "hotel", "ev_charging"} <= set(ids)


def test_doc_enum_matches_stop_categories():
    assert doc_ids() == swift_ids()


def test_score_categories_match_stop_categories():
    assert list(sc.CATEGORIES) == swift_ids()


def test_voice_requests_use_only_stop_category_ids():
    ids, used = set(swift_ids()), set()
    for line in (VOICE / "requests.jsonl").read_text().splitlines():
        case = json.loads(line)
        for obj in (case["expected"], case["context"]):
            used.update(category_queries(obj))
    assert used <= ids, used - ids
    # the new ids are exercised, not only the original eight
    assert {"atm", "parking", "hotel", "pizza", "bakery", "ice_cream", "convenience", "car_wash", "ev_charging"} <= used


def test_perfect_outputs_use_only_stop_category_ids():
    # partly_wrong.jsonl and malformed.jsonl contain deliberately invalid categories ("gas station")
    ids = set(swift_ids())
    for line in (VOICE / "outputs" / "perfect.jsonl").read_text().splitlines():
        assert set(category_queries(json.loads(line)["output"])) <= ids
