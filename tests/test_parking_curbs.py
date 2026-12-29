"""The curb table builder's reading of OpenStreetMap's parking tags (scripts/parking/curbs.py)."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location("curbs", Path(__file__).resolve().parents[1] / "scripts" / "parking" / "curbs.py")
C = importlib.util.module_from_spec(spec)
spec.loader.exec_module(C)


def test_both_speaks_for_either_side():
    assert C.encode({"parking:both": "lane"}) == C.PARKING | C.PARKING << 2
    assert C.encode({"parking:both": "no"}) == C.NONE | C.NONE << 2


def test_a_side_of_its_own_beats_both():
    assert C.encode({"parking:both": "no", "parking:right": "street_side"}) == C.NONE | C.PARKING << 2


def test_restrictions_bar_and_conditional_ones_are_only_noted():
    assert C.encode({"parking:right:restriction": "no_stopping"}) == C.NONE << 2
    assert C.encode({"parking:left": "lane", "parking:left:restriction:conditional": "no_parking @ (Mo 08:00-10:00)"}) == C.PARKING | C.SOMETIMES


def test_fee_time_limit_and_permit():
    b = C.encode({"parking:both": "lane", "parking:both:fee": "yes", "parking:both:maxstay": "2 hours", "parking:both:zone": "B"})
    assert b == C.PARKING | C.PARKING << 2 | C.PAID | C.LIMIT | C.PERMIT


def test_old_tags_still_read():
    assert C.encode({"parking:lane:both": "parallel"}) == C.PARKING | C.PARKING << 2
    assert C.encode({"parking:lane:left": "no_parking", "parking:condition:right": "residents"}) == C.NONE | C.PERMIT


def test_tags_that_say_nothing_useful_are_left_out():
    assert C.encode({"parking:both:orientation": "parallel"}) == 0
    assert C.encode({"highway": "residential"}) == 0


def test_the_file_holds_ids_in_order():
    data = C.pack({900: 5, 7: 1})
    assert data[:5] == b"LBPK\x01"
    assert data[5:] == bytes([2, 7, 1, 0xFD, 0x06, 5])  # count, id 7, then 893 more


def test_lots_say_garage_fee_and_who_may_park():
    spec = importlib.util.spec_from_file_location("lots", Path(__file__).resolve().parents[1] / "scripts" / "parking" / "lots.py")
    lots = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lots)
    assert lots.encode({"amenity": "parking", "parking": "multi-storey", "fee": "yes"}) == lots.GARAGE | lots.FEE
    assert lots.encode({"amenity": "parking", "access": "customers"}) == lots.CUSTOMERS
    assert lots.encode({"amenity": "parking", "access": "private", "fee": "no"}) == lots.PRIVATE
    assert lots.encode({"amenity": "parking", "parking": "surface", "access": "yes"}) == 0
    assert lots.encode({"parking": "underground"}) == 0
    assert lots.key("w", 7) == 29
