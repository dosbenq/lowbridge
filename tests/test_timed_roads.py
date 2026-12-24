import datetime
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "ww"))

import timed_roads as R  # noqa: E402


def road(**t):
    return {"highway": "primary", **{k.replace("__", ":"): v for k, v in t.items()}}


def test_reversible():
    assert R.kind(road(oneway="reversible")) == "r"
    assert R.kind({"highway": "motorway", "oneway": "reversible"}) == "r"
    assert R.kind(road(oneway="alternating")) is None


def test_one_way_at_certain_hours():
    assert R.kind(road(oneway__conditional="yes @ (Mo-Fr 06:45-09:30); -1 @ (Mo-Fr 15:45-18:30)")) == "o"
    assert R.kind(road(oneway="yes", oneway__conditional="-1 @ (15:00-19:00)")) == "o"
    # Only opening the other way, or repeating the road's own direction, takes nothing away.
    assert R.kind(road(oneway="yes", oneway__conditional="no @ (Sa,Su)")) is None
    assert R.kind(road(oneway="yes", oneway__conditional="yes @ (07:00-09:00)")) is None


def test_closed_at_certain_hours():
    assert R.kind(road(vehicle__conditional="no @ (Sa,Su 07:00-19:00)")) == "c"
    assert R.kind(road(vehicle__conditional="no @ (weight>3.5)")) is None
    assert R.kind(road(vehicle__conditional="destination @ (07:00-09:00)")) is None


def test_dated_rules_that_are_over_are_dropped():
    day = datetime.date(2026, 12, 14)
    def closed(when):
        return R.kind(road(vehicle__conditional=f"no @ ({when})"), day) == "c"
    assert not closed("2017 Nov 23 07:00-10:00")
    assert not closed("2026 Sept 21-2026 Nov 30")
    assert not closed("2020 Feb 01-2021 Nov 01")
    assert closed("2026 Dec 01-2027 Jan 15")
    assert closed("2026 Dec 01-2026 Dec 31")
    assert closed("Nov 15-Jan 15")


def test_the_graph_keeps_reversible_and_alternating_roads():
    # Some are the only way in (ferry terminal lanes, one-lane roads taken in turns). The engine's list is what keeps off reversible ones.
    assert R.O.classify(road(oneway="alternating"))[3] == 0
    assert R.O.classify(road(oneway="reversible"))[3] == 0
    assert R.O.classify({"highway": "motorway", "oneway": "reversible"})[3] == 1


def test_only_ways_the_graph_keeps():
    assert R.kind({"highway": "footway", "oneway": "reversible"}) is None
    assert R.kind(road(oneway="reversible", access="private")) is None


def test_writes_the_list(tmp_path):
    osm = tmp_path / "a.osm"
    osm.write_text("""<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6">
 <node id="1" lat="35.0" lon="-78.0"/><node id="2" lat="35.001" lon="-78.0"/>
 <way id="20"><nd ref="1"/><nd ref="2"/><tag k="highway" v="motorway"/><tag k="oneway" v="reversible"/></way>
 <way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
</osm>
""")
    out = tmp_path / "list.txt"
    R.main([str(osm), "--out", str(out), "--note", "test data"])
    assert out.read_text().splitlines()[1:] == ["# test data", "20 r"]


def test_reads_every_extract_in_a_folder(tmp_path):
    import osmium

    with osmium.SimpleWriter(str(tmp_path / "a.osm.pbf")) as w:
        w.add_way(osmium.osm.mutable.Way(id=20, nodes=[1, 2], tags={"highway": "primary", "oneway": "reversible"}))
    assert R.scan([tmp_path]) == {20: "r"}
