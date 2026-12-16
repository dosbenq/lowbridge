"""WW-20: cells built block by block from overlapping state extracts are the cells of one build over all of it.

A synthetic road grid with one-way streets, barriers, a turn restriction, signals and lane tags is written twice: once whole, once as two
"states" that overlap only in the ways crossing their border, as Geofabrik extracts do. The whole file goes through engine.build and
cells_v1; the two states go through us_cells (filter, one SCC decision, blocks), at finer zooms than production so that one small grid
has several blocks. Every cell must hold the same roads.
"""
import json
import random
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import cells_v1 as cv  # noqa: E402
import compare_cells as cc  # noqa: E402
import us_cells as us  # noqa: E402

from engine.build.__main__ import main as build_graph  # noqa: E402

N = 34            # grid of N x N junctions
STEP = 0.0061     # degrees between them
LAT0, LON0 = 35.90, -79.05
SPLIT = N // 2
LEVELS = {"local": (15, None), "mid": (13, 3), "hw": (12, 2)}


def make_grid(seed=20):
    rng = random.Random(seed)
    nodes, ways = {}, []
    nid = lambda r, c: 1000 + r * N + c  # noqa: E731
    for r in range(N):
        for c in range(N):
            tags = {}
            x = rng.random()
            if x < 0.03:
                tags = {"barrier": "bollard"}
            elif x < 0.10:
                tags = {"highway": "traffic_signals"}
            elif x < 0.14:
                tags = {"highway": "stop", "direction": rng.choice(["forward", "backward"])}
            nodes[nid(r, c)] = (LAT0 + r * STEP + rng.uniform(-.001, .001), LON0 + c * STEP + rng.uniform(-.001, .001), tags)
    wid = 5000

    def add(refs, tags):
        nonlocal wid
        wid += rng.randint(1, 5)
        ways.append((wid, refs, tags))
        return wid

    for axis in range(2):
        for i in range(N):
            line = [nid(i, j) if axis == 0 else nid(j, i) for j in range(N)]
            j = 0
            while j < N - 1:
                k = min(N - 1, j + rng.randint(1, 5))
                if rng.random() < 0.88:
                    hw = "primary" if i % 11 == 5 else "secondary" if i % 7 == 3 else rng.choice(["residential", "residential", "tertiary", "footway"])
                    t = {"highway": hw, "name": f"Road {axis} {i}", "tiger:county": "dropped by the filter"}
                    if rng.random() < 0.15:
                        t["oneway"] = rng.choice(["yes", "-1"])
                    if rng.random() < 0.2:
                        t.update({"lanes": "3", "turn:lanes:forward": "left|through", "maxspeed": "35 mph"})
                    if rng.random() < 0.1:
                        t.update({"maxheight": "12'4\"", "hgv:conditional": "no @ (Mo-Fr 07:00-09:00)"})
                    add(line[j:k + 1], t)
                j = k
    rels = []
    at = {}
    for w, refs, t in ways:
        if t["highway"] != "footway" and "oneway" not in t:
            for end in (refs[0], refs[-1]):
                at.setdefault(end, []).append(w)
    for n, ws in sorted(at.items()):
        if len(ws) >= 2 and not nodes[n][2] and rng.random() < 0.12:
            rels.append((90000 + len(rels), [("way", ws[0], "from"), ("node", n, "via"), ("way", ws[1], "to")], {"type": "restriction", "restriction": "no_left_turn"}))
    return nodes, ways, rels


def write_osm(path, nodes, ways, rels):
    from xml.sax.saxutils import quoteattr
    tag = lambda t: "".join(f"<tag k={quoteattr(k)} v={quoteattr(v)}/>" for k, v in t.items())  # noqa: E731
    used = {n for _, refs, _ in ways for n in refs}
    ll = [nodes[n][:2] for n in used]
    out = ['<?xml version="1.0"?><osm version="0.6">',
           f'<bounds minlat="{min(p[0] for p in ll)}" minlon="{min(p[1] for p in ll)}" maxlat="{max(p[0] for p in ll)}" maxlon="{max(p[1] for p in ll)}"/>']
    for n in sorted(used):
        la, lo, t = nodes[n]
        out.append(f'<node id="{n}" version="1" lat="{la:.7f}" lon="{lo:.7f}">{tag(t)}</node>')
    for w, refs, t in ways:
        out.append(f'<way id="{w}" version="1">' + "".join(f'<nd ref="{r}"/>' for r in refs) + tag(t) + "</way>")
    for r, members, t in rels:
        out.append(f'<relation id="{r}" version="1">' + "".join(f'<member type="{ty}" ref="{ref}" role="{role}"/>' for ty, ref, role in members) + tag(t) + "</relation>")
    out.append("</osm>")
    Path(path).write_text("".join(out))


@pytest.fixture(scope="module")
def built(tmp_path_factory):
    tmp = tmp_path_factory.mktemp("us_cells")
    nodes, ways, rels = make_grid()
    write_osm(tmp / "whole.osm", nodes, ways, rels)
    col = lambda n: (n - 1000) % N  # noqa: E731
    halves = {"west": [w for w in ways if any(col(n) <= SPLIT for n in w[1])], "east": [w for w in ways if any(col(n) > SPLIT for n in w[1])]}
    work = tmp / "work"
    (work / "filt").mkdir(parents=True)
    for name, ws in halves.items():
        ids = {w[0] for w in ws}
        write_osm(tmp / f"{name}.osm", nodes, ws, [r for r in rels if any(m[0] == "way" and m[1] in ids for m in r[1])])
        info = us.filter_extract(tmp / f"{name}.osm", work / "filt" / f"{name}.osm.pbf")
        (work / "filt" / f"{name}.json").write_text(json.dumps(info))
    for s in ("west", "east"):
        us.index_state(work, s)
    parts = [(False, us.load_topology(work, s)) for s in ("west", "east")]
    ids, comp, st = us.survivors(parts)
    (work / "scc").mkdir()
    us.np.save(work / "scc" / "kept_ids.npy", ids)
    us.np.save(work / "scc" / "kept_comp.npy", comp)
    (work / "scc" / "scc.json").write_text(json.dumps({"states": ["west", "east"]}))

    mp = pytest.MonkeyPatch()
    mp.setattr(cv, "LEVELS", LEVELS)
    mp.setattr(us, "BLOCK_Z", 12)
    mp.setattr(us, "MARGIN", 0.004)
    mp.setattr(us, "timezone_of", lambda: lambda latlon_e7: ["America/New_York"])
    blocks = us.blocks_for(work, ["west", "east"])
    infos = [us.build_block(work, x, y, "scc", "cells") for x, y in blocks]
    mp.undo()

    build_graph([str(tmp / "whole.osm"), str(tmp / "whole.graph"), "--country", "US"])
    whole = cv.Whole(tmp / "whole.graph")
    ref = tmp / "ref"
    cv.build(whole, ref, LEVELS)
    return tmp, work, blocks, infos, whole, st


def test_the_grid_is_split_into_several_blocks(built):
    _, _, blocks, infos, _, _ = built
    assert len([i for i in infos if i["cells"]]) >= 4


def test_one_decision_keeps_the_nodes_of_the_whole_build(built):
    _, work, _, _, whole, _ = built
    kept = set(us.np.load(work / "scc" / "kept_ids.npy").tolist())
    plain = set(whole.osm_id[(whole.nflags & 16) == 0].tolist())
    assert plain <= kept
    assert whole.n > 500


def test_every_cell_holds_the_same_roads_as_the_whole_build(built):
    tmp, work, *_ = built
    r = cc.compare(tmp / "ref", work / "cells")
    assert r["cells"] > 20
    assert not r["only_a"] and not r["only_b"] and not r["different"], r


def test_the_fixture_has_the_hard_cases(built):
    *_, whole, _ = built
    assert ((whole.nflags & 16) != 0).sum() > 4, "barrier copies"
    assert len(whole.tr) > 10, "turn restrictions"
    assert len(whole.feat) > 20 and len(whole.conds) > 0


def test_index_is_slim_and_every_border_edge_lands_on_a_node(built, monkeypatch):
    _, work, blocks, *_ = built
    monkeypatch.setattr(cv, "LEVELS", LEVELS)
    monkeypatch.setattr(us, "blocks_for", lambda *_: blocks)
    us.cmd_index(type("A", (), {"work": str(work), "out": "cells", "scc": "scc", "no_check": False}))
    idx = json.loads((work / "cells" / "cells.json").read_text())
    assert set(idx["cells"][0]) == set(us.SLIM)
    st = json.loads((work / "cells" / "borders.json").read_text())
    assert st["border_edges"] > 100 and st["border_edges_without_target_cell"] == 0 and st["target_nodes_missing"] == 0


def test_border_check_fails_when_a_cell_is_gone(built):
    _, work, *_ = built
    rows = json.loads((work / "cells" / "cells.json").read_text())["cells"]
    local = [r for r in rows if r["level"] == "local"]
    gone = max(local, key=lambda r: r["edges"])
    st = us.check_borders(work / "cells", [r for r in rows if r is not gone])
    assert st["border_edges_without_target_cell"] > 0


def test_island_components_survive_only_in_island_states(tmp_path):
    def part(island, ways):
        ids = us.np.array([w[0] for w in ways], us.np.int64)
        nref = us.np.array([len(w[1]) for w in ways], us.np.int32)
        refs = us.np.concatenate([w[1] for w in ways]).astype(us.np.int64)
        return island, (ids, nref, us.np.zeros(len(ways), us.np.int8), us.np.ones(len(ways), bool), refs, us.np.zeros(0, us.np.int64))
    main_ = [(i, [i, i + 1]) for i in range(1, 30)]
    island = [(i, [i, i + 1]) for i in range(100, 110)]
    ids, _, _ = us.survivors([part(False, main_), part(False, island)], min_island=5)
    assert ids.max() == 30
    ids, comp, st = us.survivors([part(False, main_), part(True, island)], min_island=5)
    assert ids.max() == 110 and st["kept_components"] == 2 and len(set(comp.tolist())) == 2
