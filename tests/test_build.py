import shutil
import struct
from pathlib import Path

import pytest

from engine.build.__main__ import main
from tests.graphfile import NONE, Graph

FIX = Path(__file__).parent / "fixtures" / "mini.osm"


@pytest.fixture(scope="module")
def g(tmp_path_factory):
    out = tmp_path_factory.mktemp("g") / "mini.graph"
    main([str(FIX), str(out)])
    return Graph(out)


def test_fixture_small():
    assert FIX.stat().st_size < 100_000


def test_header_and_counts(g):
    assert (g.magic, g.major, g.minor, g.flags) == (b"LBGR", 1, 4, 1)
    # 6 junction nodes + 1 bollard copy on the main side; island, footway, private service dropped
    assert (g.n, g.m) == (7, 13)
    assert len(g.sec) == 21 and g.meta["format"] == "lowbridge-graph" and g.meta["version"] == "1.4"
    assert g.meta["counts"]["unparsed_limits"] == 2    # maxheight=tall, both directions
    assert g.meta["timezones"] == ["America/New_York"]
    assert len(g.u32s("FWD_FIRST_OUT")) == g.n + 1 == len(g.u32s("REV_FIRST_IN"))


def test_edges_and_csr(g):
    E = g.edges()
    ways = {e["way"] for e in E}
    assert ways == {101, 102, 104, 105, 106, 108}      # 109 island, 110 footway, 111 private service gone
    assert sorted(e["way"] for e in E).count(101) == 4 and [e["way"] for e in E].count(102) == 2
    oneway = [e for e in E if e["way"] in (102, 106)]
    assert all(e["flags"] & (1 << 10) for e in oneway) and not any(e["flags"] & (1 << 10) for e in E if e["way"] == 101)
    # reverse CSR agrees with forward edges
    rev_first, rev = g.u32s("REV_FIRST_IN"), g.rows("REV_EDGES", "<II")
    for v in range(g.n):
        for src, eid in rev[rev_first[v]:rev_first[v + 1]]:
            assert E[eid]["target"] == v and E[eid]["source"] == src
    # oneway=-1 way 106 is drawn b->e but travelled e->b
    e106 = next(e for e in E if e["way"] == 106)
    assert e106["flags"] & 1 and e106["road_class"] == 6
    # weight = length / speed: way 101 tagged 30 mph, way 105 default residential 25 mph
    e101 = [e for e in E if e["way"] == 101]
    assert all(e["flags"] & (1 << 7) for e in e101) and all(e["speed"] == 48 for e in e101)
    for e in e101:
        assert abs(e["weight"] - e["length_dm"] / 10 / (30 * 1.609344 / 3.6) * 1000) < 10  # length rounded to dm
    assert all(e["speed"] == 40 and not e["flags"] & (1 << 7) for e in E if e["way"] == 105)
    # shape point: way 101 first piece has one, stored once, second direction reads it reversed
    first = [e for e in e101 if e["geom_count"]]
    assert len(first) == 2 and first[0]["geom_first"] == first[1]["geom_first"]
    assert sorted(e["flags"] & 1 for e in first) == [0, 1]
    assert len(g.rows("GEOMETRY", "<ii")) == 2   # + node 8 on the spur


def test_attributes(g):
    E = g.edges()
    a101 = g.attr(next(e for e in E if e["way"] == 101)["attr"])
    assert a101["h"] == 375 and a101["lanes"] == 2 and a101["cond_count"] == 1
    e = next(e for e in E if e["way"] == 101)
    assert e["flags"] & (1 << 8) and e["flags"] & (1 << 9)
    cond = g.rows("CONDITIONALS", "<BBBBIIIII")[a101["cond_first"]]
    assert cond[:4] == (1, 0, 0, 0) and cond[4] == 0                 # hgv = no, fully parsed
    mask = g.rows("WEEK_MASKS", "<84s")[cond[6]][0]
    assert int.from_bytes(mask, "little") >> 28 & 1 and not int.from_bytes(mask, "little") >> 27 & 1
    assert g.string(cond[7]) == "no @ (Mo-Fr 07:00-09:00)"
    a102 = g.attr(next(e for e in E if e["way"] == 102)["attr"])
    assert a102["wt"] == 907 and a102["lanes"] == 3 and a102["tl_count"] == 3
    lanes = g.rows("LANES", "<H")
    assert [x for (x,) in lanes[a102["tl_first"]:a102["tl_first"] + 3]] == [0b10, 0b1, 0b10001]
    a105 = g.attr(next(e for e in E if e["way"] == 105)["attr"])
    assert (a105["w"], a105["l"], a105["h"], a105["access"]) == (250, 1500, 0, 1)
    assert g.attr(next(e for e in E if e["way"] == 106)["attr"]) == g.attr(0)   # no restrictions: record 0
    lab = g.rows("LABELS", "<4I")[next(e for e in E if e["way"] == 101)["label"]]
    assert (g.string(lab[0]), g.string(lab[1])) == ("Main St", "US 1")
    dest = {g.string(g.rows("LABELS", "<4I")[e["label"]][2]) for e in E if e["way"] == 104}
    assert dest == {"North St", ""}                                          # destination:forward only
    signs = g.rows("LABEL_SIGNS", "<2I")
    assert len(signs) == len(g.rows("LABELS", "<4I")) and signs[0] == (0, 0)
    sg = {tuple(g.string(x) for x in signs[e["label"]]) for e in E if e["way"] == 104}
    assert sg == {("NC 54 East", "Main Street"), ("", "")}                   # destination:ref / :street, forward only


def test_node_flags_and_barrier(g):
    flags = [x for (x,) in g.rows("NODE_FLAGS", "<H")]
    assert sum(f & 1 for f in flags) == 1 and sum(f & 16 for f in flags) // 16 == 1   # signal at c, bollard copy
    osm_ids = [x for (x,) in g.rows("NODE_OSM_IDS", "<Q")]
    assert 9 not in osm_ids and osm_ids.count(10) == 1                   # dead side of the bollard cut away


def test_turn_restrictions(g):
    E = g.edges()
    tr, re_ = g.rows("TURN_RESTRICTIONS", "<IBBHI"), g.u32s("RESTRICTION_EDGES")
    seqs = [(re_[f:f + c], ap, exc, cond) for f, c, ap, exc, cond in tr]
    assert [s[0][0] for s in seqs] == sorted(s[0][0] for s in seqs)
    ways = lambda s: [E[e]["way"] for e in s]
    no_left = [s for s in seqs if ways(s[0]) == [101, 104]]
    assert len(no_left) == 1 and no_left[0][1:] == (0, 1, NONE)             # except=hgv bit 0
    only = [s for s in seqs if ways(s[0]) == [102, 106]]                     # only_straight_on -> ban e->b
    assert len(only) == 1 and E[only[0][0][0]]["target"] == E[only[0][0][1]]["source"]
    via = [s for s in seqs if len(s[0]) > 2]
    assert len(via) == 1 and ways(via[0][0]) == [105, 102, 102, 104] and via[0][1] == 1   # restriction:hgv
    for s in seqs:
        assert all(E[a]["target"] == E[b]["source"] for a, b in zip(s[0], s[0][1:]))


@pytest.mark.parametrize("name,country,tz,want", [
    # way -> (speed km/h, tagged?)
    ("de", "DE", "Europe/Berlin", {100: (70, 1), 101: (50, 1), 102: (48, 1), 103: (19, 1), 104: (130, 0),
                                   105: (30, 0), 106: (80, 0), 107: (50, 0)}),
    ("in", "IN", "Asia/Kolkata", {100: (60, 1), 101: (70, 1), 102: (120, 1), 103: (70, 0), 104: (50, 0),
                                  105: (40, 0), 106: (40, 1)}),
    ("mini", "US", "America/New_York", {101: (48, 1), 105: (40, 0)}),
])
def test_country_speeds(tmp_path, name, country, tz, want):
    out = tmp_path / f"{name}.graph"
    main([str(FIX.parent / f"{name}.osm"), str(out)])     # country auto-detected from the header bbox
    g = Graph(out)
    assert g.meta["country"] == country and g.meta["timezones"] == [tz]
    E = {e["way"]: e for e in g.edges()}
    for way, (kmh, tagged) in want.items():
        assert (E[way]["speed"], E[way]["flags"] >> 7 & 1) == (kmh, tagged), way


def test_country_override_and_bare_speed(tmp_path):
    de = FIX.parent / "de.osm"
    out = tmp_path / "x.graph"
    main([str(de), str(out), "--country", "US"])         # forced US: bare 70 is mph, US defaults
    E = {e["way"]: e for e in Graph(out).edges()}
    assert E[100]["speed"] == 113 and E[104]["speed"] == 105
    main([str(de), str(out), "--bare-speed", "mph"])     # unit override only
    E = {e["way"]: e for e in Graph(out).edges()}
    assert E[100]["speed"] == 113 and E[104]["speed"] == 130


def test_detect_needs_whole_bbox_inside_one_country():
    from engine.build.country import detect, detect_bbox
    assert detect_bbox((-84.32, 32.56, -73.74, 36.59)) == "US"           # NC header
    assert detect_bbox((7.37, 47.19, 10.51, 49.79)) == "DE"              # Baden-Wuerttemberg header
    assert detect_bbox((70.0, 5.94, 95.56, 19.92)) == "IN"               # southern-zone header
    for b in [(-141, 41.7, -52.6, 83.1), (-118.4, 14.5, -86.7, 32.7),      # Canada, Mexico: not US
              (-10.7, 51.3, -5.9, 55.5), (9.5, 46.4, 17.2, 49.0)]:        # Ireland not GB, Austria not DE
        with pytest.raises(ValueError, match="--country"):
            detect_bbox(b)


def test_exit_number_from_motorway_junction_ref(tmp_path):
    osm = tmp_path / "exit.osm"
    osm.write_text("""<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6" generator="hand"><bounds minlat="35.89" minlon="-78.91" maxlat="35.91" maxlon="-78.87"/>
  <node id="1" version="1" lat="35.90" lon="-78.90"/>
  <node id="2" version="1" lat="35.90" lon="-78.89"><tag k="highway" v="motorway_junction"/><tag k="ref" v="279B"/></node>
  <node id="3" version="1" lat="35.90" lon="-78.88"/><node id="4" version="1" lat="35.899" lon="-78.885"/>
  <way id="1" version="1"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="highway" v="motorway"/><tag k="ref" v="I 40"/></way>
  <way id="2" version="1"><nd ref="2"/><nd ref="4"/><tag k="highway" v="motorway_link"/><tag k="destination:ref" v="I 885 North"/></way>
  <way id="3" version="1"><nd ref="4"/><nd ref="3"/><tag k="highway" v="motorway_link"/></way>
  <way id="4" version="1"><nd ref="3"/><nd ref="1"/><tag k="highway" v="primary"/></way>
</osm>""")
    out = tmp_path / "exit.graph"
    main([str(osm), str(out), "--country", "US"])
    g = Graph(out)
    L, S = g.rows("LABELS", "<4I"), g.rows("LABEL_SIGNS", "<2I")
    ramp = next(e for e in g.edges() if e["way"] == 2)
    assert g.string(L[ramp["label"]][3]) == "279B" and g.string(S[ramp["label"]][0]) == "I 885 North"
    assert all(g.string(L[e["label"]][3]) == "" for e in g.edges() if e["way"] != 2)


def test_car_ferry_edges(tmp_path):
    osm = tmp_path / "ferry.osm"
    osm.write_text("""<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6" generator="hand"><bounds minlat="35.0" minlon="-76.0" maxlat="35.1" maxlon="-75.9"/>
  <node id="1" version="1" lat="35.00" lon="-76.00"/><node id="2" version="1" lat="35.00" lon="-75.99"/>
  <node id="3" version="1" lat="35.00" lon="-75.95"/><node id="4" version="1" lat="35.00" lon="-75.94"/>
  <way id="1" version="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="primary"/></way>
  <way id="2" version="1"><nd ref="2"/><nd ref="3"/><tag k="route" v="ferry"/><tag k="motor_vehicle" v="yes"/><tag k="name" v="Test Ferry"/></way>
  <way id="3" version="1"><nd ref="3"/><nd ref="4"/><tag k="highway" v="primary"/></way>
  <way id="4" version="1"><nd ref="2"/><nd ref="4"/><tag k="route" v="ferry"/><tag k="foot" v="yes"/></way>
</osm>""")
    out = tmp_path / "ferry.graph"
    main([str(osm), str(out), "--country", "US"])
    E = Graph(out).edges()
    assert sorted({e["way"] for e in E}) == [1, 2, 3]  # the passenger ferry is not built
    ferry = [e for e in E if e["way"] == 2]
    assert len(ferry) == 2 and all(e["flags"] & 16 and e["road_class"] == 255 for e in ferry)
    assert not any(e["flags"] & 16 for e in E if e["way"] != 2)
    # no duration tag: 12 km/h over 3.65 km (13.2 min) plus the 20 min boarding wait, in both directions
    assert all(abs(e["weight"] / 1000 - (e["length_dm"] / 10 / (12 / 3.6) + 1200)) < 1 and e["speed"] == 12 for e in ferry)


def test_ferry_duration_and_boarding_once(tmp_path):
    osm = tmp_path / "ferry2.osm"
    osm.write_text("""<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6" generator="hand"><bounds minlat="35.0" minlon="-76.0" maxlat="35.1" maxlon="-75.9"/>
  <node id="1" version="1" lat="35.00" lon="-76.00"/><node id="2" version="1" lat="35.00" lon="-75.99"/>
  <node id="3" version="1" lat="35.00" lon="-75.97"/><node id="4" version="1" lat="35.00" lon="-75.95"/>
  <node id="5" version="1" lat="35.00" lon="-75.94"/><node id="6" version="1" lat="35.01" lon="-75.97"/>
  <way id="1" version="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="primary"/></way>
  <way id="2" version="1"><nd ref="2"/><nd ref="3"/><nd ref="4"/><tag k="route" v="ferry"/><tag k="motor_vehicle" v="yes"/><tag k="duration" v="00:30"/></way>
  <way id="3" version="1"><nd ref="4"/><nd ref="5"/><tag k="highway" v="primary"/></way>
  <way id="4" version="1"><nd ref="3"/><nd ref="6"/><tag k="highway" v="primary"/></way>
</osm>""")  # the ferry way is split into two edges per direction by the road at node 3
    out = tmp_path / "ferry2.graph"
    main([str(osm), str(out), "--country", "US"])
    g = Graph(out)
    E, osm_id = g.edges(), [x for (x,) in g.rows("NODE_OSM_IDS", "<Q")]
    ferry = [(osm_id[e["source"]], osm_id[e["target"]], e["weight"] / 1000, e["length_dm"] / 10) for e in E if e["way"] == 2]
    assert len(ferry) == 4
    # the crossing takes the tagged 30 min over the whole way, split by length, and only the edge that boards adds 20 min
    total = sum(f[3] for f in ferry) / 2
    for a, b, secs, length in ferry:
        boards = (a, b) in ((2, 3), (4, 3))
        assert abs(secs - (length / total * 1800 + (1200 if boards else 0))) < 1

def test_speed_units_and_features(tmp_path):
    out = tmp_path / "signs.graph"
    main([str(FIX.parent / "signs.osm"), str(out), "--country", "US"])
    g = Graph(out)
    assert (g.n, g.m) == (4, 6)
    E, osm = g.edges(), [x for (x,) in g.rows("NODE_OSM_IDS", "<Q")]
    assert all(e["flags"] & (1 << 11) and e["flags"] & (1 << 7) for e in E)    # 35 mph and bare 40 (US): mph
    assert {e["way"]: e["speed"] for e in E} == {1: 56, 2: 64}
    cond = g.rows("CONDITIONALS", "<BBBBIIIIB3x")
    assert [(c[0], c[4], c[8]) for c in cond] == [(7, 40, 1)]                  # 25 mph, unit byte 1 = mph
    got = sorted((E[e]["way"], osm[E[e]["source"]], osm[E[e]["target"]], round(f / 65535, 2), t, d, g.string(s))
                 for e, s, f, t, d in g.rows("FEATURES", "<IIHBB"))
    assert got == sorted([
        (1, 1, 3, 0.5, 1, 1, ""),                       # stop, direction=forward: eastbound only
        (1, 1, 3, 1.0, 2, 0, ""), (1, 5, 3, 1.0, 2, 0, ""), (2, 6, 3, 1.0, 2, 0, ""),  # untagged give_way, all approaches
        (1, 3, 5, 0.5, 4, 2, "full"), (1, 5, 3, 0.5, 4, 2, "full"),               # level crossing, both directions
        (1, 3, 5, 0.5, 5, 2, "hump"), (1, 5, 3, 0.5, 5, 2, "hump"),               # traffic calming
        (1, 3, 5, 0.5, 7, 0, "35 mph"), (1, 5, 3, 0.5, 7, 0, "35 mph"),           # enforcement relation `from` node
        (2, 3, 6, 1.0, 6, 0, "animal_crossing"),                                  # hazard on a way end
        (2, 6, 3, 0.5, 3, 1, ""),                       # signals, traffic_signals:direction=backward
    ])
    rows = g.rows("FEATURES", "<IIHBB")
    assert rows == sorted(rows, key=lambda r: (r[0], r[2]))                     # sorted by edge, then position
    c = g.meta["counts"]
    assert c["feature_speed_camera"] == 1 and c["enforcement_relations"] == 1     # off-road camera node not placed
    assert c["feature_stop_direction_f"] == 1 and c["feature_give_way_direction_untagged"] == 1


def test_two_way_lanes_split(tmp_path):
    osm = FIX.read_text()
    extra = ('<way id="901" version="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="secondary"/><tag k="lanes" v="5"/>'
             '<tag k="turn:lanes:forward" v="left|through"/></way>'
             '<way id="902" version="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="secondary"/><tag k="lanes" v="5"/>'
             '<tag k="lanes:forward" v="2"/><tag k="lanes:backward" v="2"/><tag k="lanes:both_ways" v="1"/></way>')
    assert "</osm>" in osm
    src = tmp_path / "t.osm"
    src.write_text(osm.replace("</osm>", extra + "</osm>"))
    out = tmp_path / "t.graph"
    main([str(src), str(out)])
    G = Graph(out)
    # forward edge: turn lane evidence says 2 of 5; backward gets 3 (the stored lanes value is per travel direction)
    assert sorted(G.attr(e["attr"])["lanes"] for e in G.edges() if e["way"] == 901) == [2, 3]
    assert [(G.attr(e["attr"])["lanes"], G.attr(e["attr"])["both_ways"]) for e in G.edges() if e["way"] == 902] == [(2, 1), (2, 1)]
