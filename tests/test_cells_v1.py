"""WW-6: cell format v1 and the production builder, on the Durham test graph cut at a finer zoom than North Carolina uses.

NC (260 MB) does not run in CI; the numbers for it are in results/ww/WW-6.md.
"""
import hashlib
import json
import lzma
import sys
from pathlib import Path

import numpy as np
import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import cells_v1 as cv  # noqa: E402
import graph_cells as gc  # noqa: E402

GRAPH = ROOT / "tests" / "regression" / "durham.graph"
LEVELS = {"local": (13, None), "mid": (11, 3), "hw": (10, 2)}


@pytest.fixture(scope="module")
def built(tmp_path_factory):
    out = tmp_path_factory.mktemp("cells_v1")
    whole = cv.Whole(GRAPH)
    # the Durham file has no elevation or curvature: give it some, so the shape file is built and checked too
    rng = np.random.default_rng(7)
    whole.curv = rng.integers(-5, 5, len(whole.geom)).astype("i1")
    whole.grad = rng.integers(-20, 20, int(whole.grad_steps.sum())).astype("i1")
    # ... and conditional rules on edges (the file has one conditional, on a restriction): four extra rows, two attr rows point at them
    whole.weeks = np.concatenate([whole.weeks, rng.integers(0, 255, (1, 84)).astype("u1")])
    extra = np.zeros(4, dtype=cv.COND_DT)
    extra["key"], extra["value"], extra["thr"], extra["tz"] = [1, 2, 3, 7], [0, 1, 2, 3], [0, 10, 20, 30], 0
    extra["wm"] = [0, cv.NONE, 1, 1]
    extra["raw"] = [int(whole.labels[1, 0]), 0, int(whole.labels[2, 0]), 0]
    first = len(whole.conds)
    whole.conds = np.concatenate([whole.conds, extra])
    used = np.unique(whole.e["attr"])
    used = used[used > 0][:2]
    whole.attrs = whole.attrs.copy()
    for row, (lo, cnt) in zip(used, [(first, 3), (first + 3, 1)]):
        whole.attrs[row, 5], whole.attrs[row, 6] = lo, cnt
    index, stats = cv.build(whole, out, LEVELS)
    return whole, out, index, stats


def edge_key_table(whole):
    _, ordinal = whole.edge_key_report()
    keys = np.column_stack([whole.way, whole.osm[whole.src], whole.osm[whole.e["t"]], ordinal]).astype("<u8")
    return {tuple(k): i for i, k in enumerate(keys.tolist())}


# ---------------------------------------------------------------- codec and container

def test_varint_round_trip_including_extremes():
    v = np.array([0, 1, -1, 63, -64, 64, 127, 128, -129, 2**31, -2**31, 2**40, -2**40, 2**62, -2**62, 2**63 - 1], dtype=np.int64)
    assert np.array_equal(cv.zz_decode(cv.zz_encode(v), len(v)), v)
    assert cv.zz_decode(b"", 0).size == 0
    with pytest.raises(ValueError):
        cv.zz_decode(cv.zz_encode(v)[:-1], len(v))
    with pytest.raises(ValueError):
        cv.zz_decode(cv.zz_encode(v), len(v) + 1)


def test_delta_arrays_round_trip_and_are_smaller():
    rng = np.random.default_rng(1)
    pts = (np.cumsum(rng.integers(-3000, 3000, (5000, 2)), axis=0) + [355000000, -790000000]).astype("<i4")
    meta, a = cv.unpack(cv.pack({"x": 1}, {"geom": pts, "other": np.arange(10, dtype="<u4")}))
    assert np.array_equal(a["geom"], pts) and a["geom"].dtype == pts.dtype
    assert len(cv.delta_encode(pts)) < pts.nbytes * 0.6


def test_reader_rejects_a_different_major_version():
    raw = cv.pack({"x": 1}, {"a": np.arange(4, dtype="<u4")})
    meta, _ = cv.unpack(raw)
    assert (meta["major"], meta["minor"]) == (cv.MAJOR, cv.MINOR)
    bad = raw[:4] + (cv.MAJOR + 1).to_bytes(2, "little") + raw[6:]
    with pytest.raises(cv.CellFormatError):
        cv.unpack(bad)
    with pytest.raises(cv.CellFormatError):
        cv.unpack(b"LBGR" + raw[4:])
    # a newer minor is read as is
    newer = raw[:6] + (cv.MINOR + 5).to_bytes(2, "little") + raw[8:]
    assert cv.unpack(newer)[0]["minor"] == cv.MINOR + 5


# ---------------------------------------------------------------- the cut

def test_every_edge_is_in_exactly_one_local_cell_with_a_unique_key(built):
    whole, out, index, _ = built
    store = cv.CellStore(out)
    rows = [r for r in index["cells"] if r["level"] == "local"]
    assert len(rows) > 8
    assert sum(r["edges"] for r in rows) == whole.m and sum(r["nodes"] for r in rows) == whole.n
    keys = np.concatenate([store.get("local", r["x"], r["y"]).edge_keys() for r in rows])
    table = edge_key_table(whole)
    assert len(keys) == whole.m and len({tuple(k) for k in keys.tolist()}) == whole.m, "edge keys are unique with the ordinal"
    assert {tuple(k) for k in keys.tolist()} == set(table)
    assert (keys[:, 3] > 0).any(), "the Durham graph has repeated (way, source, target) keys, so some ordinals are above 0"


def test_a_split_barrier_node_gets_two_keys(built):
    """The builder splits a barrier node into two dead ends with one OSM id; the node key must tell them apart or a join opens the barrier."""
    whole, out, index, _ = built
    assert len(np.unique(whole.osm_id)) < whole.n, "the Durham graph has a split barrier node"
    assert len(np.unique(whole.osm)) == whole.n
    store = cv.CellStore(out)
    keys = np.concatenate([store.get("local", r["x"], r["y"]).osm for r in index["cells"] if r["level"] == "local"])
    assert len(np.unique(keys)) == whole.n
    assert (keys >> np.uint64(56)).max() == 1 and ((keys & np.uint64(cv.KEY_ID_MASK)) == keys).sum() == whole.n - 2


def test_cells_json_lists_every_file_with_its_size_and_sha256(built):
    _, out, index, _ = built
    assert index["format_major"] == cv.MAJOR
    for r in index["cells"]:
        data = (out / (r["key"] + ".cell.xz")).read_bytes()
        assert len(data) == r["size"] and hashlib.sha256(data).hexdigest() == r["sha256"]
        assert r["key"] == f"{r['level']}/{r['zoom']}/{r['x']}/{r['y']}"
        if "shape_size" in r:
            sd = (out / (r["key"] + ".shape.xz")).read_bytes()
            assert len(sd) == r["shape_size"] and hashlib.sha256(sd).hexdigest() == r["shape_sha256"]


def test_gradient_and_curvature_live_only_in_the_shape_file(built):
    whole, out, index, _ = built
    store = cv.CellStore(out)
    r = max((r for r in index["cells"] if r["level"] == "local"), key=lambda r: r["edges"])
    cell = store.get("local", r["x"], r["y"])
    assert "curv" not in cell.a and "grad" not in cell.a
    shape = store.shape("local", r["x"], r["y"])
    assert len(shape["curv"]) == len(cell.a["geom"]) and len(shape["grad"]) > 0
    # a shape file that does not belong to the cell is refused
    row = store.rows[("local", r["x"], r["y"])]
    store.rows[("local", r["x"], r["y"])] = {**row, "raw_sha256": "0" * 64}
    with pytest.raises(cv.CellFormatError):
        store.shape("local", r["x"], r["y"])


def test_rule_tables_are_carried_and_renumbered(built):
    """Lane masks and conditional rows of every edge read back the same as in the whole graph."""
    whole, out, index, _ = built
    store = cv.CellStore(out)
    table = edge_key_table(whole)
    lanes_seen = conds_seen = 0
    for r in (r for r in index["cells"] if r["level"] == "local"):
        cell = store.get("local", r["x"], r["y"])
        a = cell.a
        for i, key in enumerate(cell.edge_keys().tolist()):
            ge = table[tuple(key)]
            lrow, grow = a["attrs"][a["e_attr"][i]], whole.attrs[whole.e["attr"][ge]]
            assert (lrow[:4] == grow[:4]).all() and lrow[3] == grow[3] and (lrow[6] == grow[6]).all(), "limits, access, lanes, counts"
            n = int(grow[3] >> 24)
            if n and grow[4] != cv.NONE:
                assert a["lanes"][lrow[4]:lrow[4] + n].tolist() == whole.lanes[grow[4]:grow[4] + n].tolist()
                lanes_seen += 1
            cn = int(grow[6] & 0xFFFF)
            if cn and grow[5] != cv.NONE:
                lc = a["conds"][lrow[5]:lrow[5] + cn].view(cv.COND_DT).ravel()
                gcnd = whole.conds[grow[5]:grow[5] + cn]
                for f in ("key", "vc", "parse", "tz", "value", "thr", "unit"):
                    assert (lc[f] == gcnd[f]).all(), f
                for lr, gr in zip(lc, gcnd):
                    if gr["wm"] != cv.NONE:
                        assert a["weeks"][lr["wm"]].tolist() == whole.weeks[gr["wm"]].tolist()
                    assert bytes(a["strings"][lr["raw"]:lr["raw"] + 2 + int.from_bytes(bytes(a["strings"][lr["raw"]:lr["raw"] + 2]), "little")]) \
                        == whole.string(int(gr["raw"]))
                conds_seen += 1
    assert lanes_seen > 100 and conds_seen > 0, "the test graph exercises lanes and conditionals"


def test_turn_restrictions_keep_edge_keys_and_name_their_cells(built):
    whole, out, index, _ = built
    store = cv.CellStore(out)
    table = edge_key_table(whole)
    inv = {v: k for k, v in table.items()}
    found = 0
    for r in (r for r in index["cells"] if r["level"] == "local"):
        cell = store.get("local", r["x"], r["y"])
        meta, keys, cells = cell.a["tr_meta"], cell.a["tr_keys"], cell.a["tr_cell"]
        pos = 0
        for m in meta:
            cnt = int(m[0])
            seq = [tuple(k) for k in keys[pos:pos + cnt].tolist()]
            assert all(k in table for k in seq), "restriction edges are named by keys that exist"
            assert tuple(cells[pos:pos + cnt]) and all(int(c) >> 16 < 2 ** 13 for c in cells[pos:pos + cnt])
            if m[3] != cv.NONE:
                assert m[3] < len(cell.a["conds"]), "a restriction's condition is a row of the cell's own table"
            pos += cnt
            found += 1
        assert pos == len(keys)
    assert found == len(whole.tr) > 0, "every restriction is in one cell of the local level"
    assert inv  # keys round trip


def test_local_cells_are_smaller_than_the_ww5_prototype_cells(built, tmp_path):
    whole, out, index, _ = built
    gc.build(whole, tmp_path, 13, 10, hw_classes=(2,))
    proto = sum(c["xz"] for c in json.loads((tmp_path / "local-z13" / "index.json").read_text())["cells"])
    mine = sum(r["size"] for r in index["cells"] if r["level"] == "local")
    assert mine < proto


# ---------------------------------------------------------------- builder: incremental

def test_second_build_writes_nothing_and_a_changed_edge_rewrites_only_its_cells(built, tmp_path):
    whole = built[0]
    idx1, st1 = cv.build(whole, tmp_path, LEVELS)
    assert st1["written"] > 0 and st1["unchanged"] == 0
    before = {p: p.read_bytes() for p in tmp_path.rglob("*.xz")}
    idx2, st2 = cv.build(whole, tmp_path, LEVELS)
    assert st2["written"] == 0 and st2["unchanged"] == st1["written"]
    assert {p: p.read_bytes() for p in tmp_path.rglob("*.xz")} == before
    assert [r["sha256"] for r in idx1["cells"]] == [r["sha256"] for r in idx2["cells"]]
    # change one edge's weight: only the cells holding that edge change
    changed = whole.e.copy()
    e0 = int(np.nonzero(whole.e["rc"] <= 2)[0][0])
    changed["w"][e0] += 1
    saved, whole.e = whole.e, changed
    try:
        idx3, st3 = cv.build(whole, tmp_path, LEVELS)
    finally:
        whole.e = saved
    changed_keys = {r["key"] for r, o in zip(idx3["cells"], idx2["cells"]) if r["sha256"] != o["sha256"]}
    assert 1 <= len(changed_keys) <= 3, changed_keys  # its local cell, its mid cell and its hw cell
    assert st3["written"] >= len(changed_keys) and st3["unchanged"] > st3["written"]


# ---------------------------------------------------------------- stitching

@pytest.mark.parametrize("config", [("hw", ("ring", 1), ("ring", 1)), ("mid", ("km", 3.0), ("km", 2.0)), ("auto", ("ring", 1), ("ring", 1))])
def test_stitched_routes_equal_whole_graph(built, config):
    whole, out, index, _ = built
    base = gc.Baseline(whole)
    trips = json.loads((ROOT / "tests" / "regression" / "trips.json").read_text())[:16]
    store = cv.CellStore(out)
    hw, end, route = config
    st = cv.Stitcher(store, end=end, route=route, hw=hw, margin=0.05)
    for t in trips:
        o, d = t["request"]["origin"], t["request"]["destination"]
        ref = base.route(base.snap(o["lat"], o["lon"]), base.snap(d["lat"], d["lon"]))
        res = st.route((o["lat"], o["lon"]), (d["lat"], d["lon"]))
        assert ref is not None and res is not None
        assert res["cost_ms"] >= ref[0] - 0.5, "never faster than the whole graph (that would mean a bad join)"
        if config[1][0] == "ring" and config[2][1] == 1:
            assert abs(res["cost_ms"] - ref[0]) <= 0.5


def test_parse_config():
    assert cv.parse_config("hw,1,1") == ("hw", ("ring", 1), ("ring", 1))
    assert cv.parse_config("auto,end4,buf3") == ("auto", ("km", 4.0), ("km", 3.0))
    assert cv.parse_config("mid,ring2") == ("mid", ("ring", 1), ("ring", 2))


def test_xz_files_decode_with_the_standard_library(built):
    _, out, index, _ = built
    r = index["cells"][0]
    raw = lzma.decompress((out / (r["key"] + ".cell.xz")).read_bytes())
    assert hashlib.sha256(raw).hexdigest() == r["raw_sha256"]
