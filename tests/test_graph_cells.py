"""WW-5: cut the Durham test graph into cells at a finer zoom than NC uses, stitch them, and check that routes are unchanged.

NC itself (260 MB) does not run in CI; this checks the cutter, the container, the border join and the corridor loop on a graph that
is split into many cells. The NC numbers are in results/ww/WW-5.md.
"""
import json
import sys
from pathlib import Path

import numpy as np
import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import graph_cells as gc  # noqa: E402

GRAPH = ROOT / "tests" / "regression" / "durham.graph"
LOCAL_Z, HW_Z = 13, 10


@pytest.fixture(scope="module")
def cells(tmp_path_factory):
    out = tmp_path_factory.mktemp("cells")
    whole = gc.Whole(GRAPH)
    gc.build(whole, out, LOCAL_Z, HW_Z, hw_classes=(2,))
    return whole, out


def test_cells_cover_every_edge_once(cells):
    whole, out = cells
    idx = json.loads((out / f"local-z{LOCAL_Z}" / "index.json").read_text())
    assert len(idx["cells"]) > 8, "the test graph should be cut into many cells"
    assert sum(c["edges"] for c in idx["cells"]) == whole.m
    assert sum(c["nodes"] for c in idx["cells"]) == whole.n
    assert sum(c["border"] for c in idx["cells"]) > 0


def test_cell_round_trip_keeps_keys_and_weights(cells):
    whole, out = cells
    idx = json.loads((out / f"local-z{LOCAL_Z}" / "index.json").read_text())["cells"]
    seen = set()
    for c in idx:
        cell = gc.CellStore(out, LOCAL_Z, HW_Z, "primary").get("local", c["x"], c["y"])
        src = np.repeat(np.arange(len(cell.osm)), np.diff(cell.first.astype(np.int64)))
        tgt_osm = np.where(cell.tgt != gc.NONE, cell.osm[np.minimum(cell.tgt, len(cell.osm) - 1)], 0).astype("<u8")
        tgt_osm[cell.b_edge] = cell.b_osm
        keys = set(zip(cell.a["e_way"].tolist(), cell.osm[src].tolist(), tgt_osm.tolist(), cell.a["e_kord"].tolist()))
        assert len(keys) == len(src), "edge keys must be unique inside a cell"
        assert not (keys & seen), "an edge is in exactly one cell"
        seen |= keys
    assert len(seen) == whole.m


def test_stitched_routes_equal_whole_graph(cells):
    whole, out = cells
    base = gc.Baseline(whole)
    trips = json.loads((ROOT / "tests" / "regression" / "trips.json").read_text())[:16]
    store = gc.CellStore(out, LOCAL_Z, HW_Z, "primary")
    stitcher = gc.Stitcher(store, endpoint_ring=1, corridor_ring=1)
    checked = 0
    for t in trips:
        o, d = t["request"]["origin"], t["request"]["destination"]
        ref = base.route(base.snap(o["lat"], o["lon"]), base.snap(d["lat"], d["lon"]))
        res = stitcher.route((o["lat"], o["lon"]), (d["lat"], d["lon"]))
        assert ref is not None and res is not None
        # never faster than the whole graph (that would mean a bad join), and here with a ring of 1 the same cost
        assert res["cost_ms"] >= ref[0] - 0.5
        assert abs(res["cost_ms"] - ref[0]) <= 0.5
        checked += 1
    assert checked == 16
