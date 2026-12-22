"""WW-20: graph cells for the whole US on a 32 GB Mac, built one zoom-6 block at a time with the same result as one national build.

Result and measurements: results/ww/WW-20.md. Cell format: docs/interfaces/graph_cells.md (v1, unchanged).

  uv run python scripts/ww/us_cells.py fetch  --work data/ww20 [--states north-carolina,virginia] [--jobs 3]
  uv run python scripts/ww/us_cells.py scc    --work data/ww20
  uv run --with timezonefinder python scripts/ww/us_cells.py cells --work data/ww20 [--jobs 2]
  uv run python scripts/ww/us_cells.py index  --work data/ww20

The route, and why it gives the cells of a single whole-country build:

1. `fetch`: each state's Geofabrik extract of one fixed date is downloaded, cut down to what engine.build reads (car roads and car
   ferries with the tags it parses, their nodes, restriction and speed-camera relations) and the download is deleted.
2. `scc`: the one decision of the graph builder that is not local is which nodes are in the largest strongly connected component. It is
   taken once, on the topology of all states together (ways de-duplicated by id), and saved as a sorted list of surviving node ids.
   Alaska and Hawaii keep every component of at least MIN_ISLAND nodes, so each island and each separate network stays routable in itself.
3. `cells`: for every zoom-6 tile, the ways with a node in the tile (plus a margin) and two rings of ways connected to them are read from
   the states that overlap it, put in way-id order, and run through engine.build with the saved decision. A junction, a barrier split,
   an edge key or a turn restriction of anything the tile owns then comes out as in the national graph. Only the cells inside the tile
   are written: a zoom-6 tile owns its whole `hw` cell, its 16 `mid` cells and its 256 `local` cells, so no cell is merged from parts.
4. `index`: one cells.json from the finished blocks, with a check that every border edge's target cell exists.

Every step skips what is already finished, so a stopped run is started again with the same command.
"""
import argparse
import json
import lzma
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from array import array
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "scripts" / "ww"))

import osmium  # noqa: E402

from engine.build import graph as G  # noqa: E402
from engine.build import osm as O  # noqa: E402
from engine.build import restrict, write  # noqa: E402

DATE = "261215"  # Geofabrik's dated extracts: the OSM data of 2026-12-15, the same day for every state
BUILT_AT = "2026-12-16T00:00:00Z"  # `graph_built_at` of every cell: one value, so a rebuild gives the same bytes
URL = "https://download.geofabrik.de/north-america/us/{s}/{s}-{d}.osm.pbf"
STATES = """alabama alaska arizona arkansas california colorado connecticut delaware district-of-columbia florida georgia hawaii idaho
illinois indiana iowa kansas kentucky louisiana maine maryland massachusetts michigan minnesota mississippi missouri montana nebraska
nevada new-hampshire new-jersey new-mexico new-york north-carolina north-dakota ohio oklahoma oregon pennsylvania rhode-island
south-carolina south-dakota tennessee texas utah vermont virginia washington west-virginia wisconsin wyoming""".split()
# NAV-8: territories are not in the default 51 (`--states` names them). Each is a set of islands or a separate landmass, so, like Alaska and
# Hawaii, they keep every component of MIN_ISLAND nodes or more. Geofabrik serves both under north-america/us/ with the state URL pattern.
TERRITORIES = ("puerto-rico", "us-virgin-islands")
ISLAND_STATES = ("alaska", "hawaii") + TERRITORIES
MIN_ISLAND = 200  # nodes
BLOCK_Z = 6
MARGIN = 0.05  # degrees around a block's tile
MIN_FREE_GB = float(os.environ.get("LB_MIN_FREE_GB", "25"))  # NAV-8: lowered by the caller for small runs on a full disk
ZONE_FALLBACK = "America/New_York"

# Way tags engine.build reads (osm.py): everything else is dropped from the filtered extracts.
KEEP_KEYS = ("highway", "route", "motorcar", "motor_vehicle", "vehicle", "access", "area", "service", "oneway", "junction", "toll", "tunnel",
             "bridge", "duration", "name", "ref", "destination", "maxspeed", "maxheight", "maxwidth", "maxlength", "maxweight",
             "maxweightrating", "maxaxleload", "hgv", "hgv_articulated", "hazmat", "lanes", "turn")
NODE_HIGHWAY = {"traffic_signals", "stop", "give_way", "mini_roundabout", "speed_camera", "motorway_junction"}


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def free_gb(path):
    return shutil.disk_usage(path).free / 1e9


def need_disk(path, gb):
    """Stop before a step that could take the disk below MIN_FREE_GB."""
    if free_gb(path) < MIN_FREE_GB + gb:
        raise SystemExit(f"{free_gb(path):.1f} GB free; this step needs {gb} GB and {MIN_FREE_GB} GB must stay free")


# ---------------------------------------------------------------- 1. fetch and filter

def way_tags(t):
    return {k: v for k, v in t.items() if k.split(":", 1)[0] in KEEP_KEYS and not k.startswith("name:")}


def keep_node(t):
    return (t.get("highway") in NODE_HIGHWAY or "barrier" in t or "maxheight" in t or "junction:ref" in t or t.get("railway") == "level_crossing"
            or "traffic_calming" in t or "hazard" in t)


def filter_extract(src, dst):
    """Cut one extract down to what engine.build reads. Returns counts and the extract's header bbox."""
    src, dst = str(src), Path(dst)
    tmp = dst.with_name(dst.name.replace(".osm.pbf", ".part.osm.pbf"))
    box = osmium.io.Reader(src).header().box()
    bbox = [box.bottom_left.lon, box.bottom_left.lat, box.top_right.lon, box.top_right.lat] if box.valid() else [-180, -90, 180, 90]
    cnt = Counter()
    with osmium.BackReferenceWriter(str(tmp), ref_src=src, overwrite=True) as w:
        fp = osmium.FileProcessor(src, osmium.osm.NODE | osmium.osm.WAY | osmium.osm.RELATION).with_filter(
            osmium.filter.KeyFilter("highway", "route", "barrier", "maxheight", "junction:ref", "type", "railway", "traffic_calming", "hazard"))
        for o in fp:
            if o.is_way():
                t = {x.k: x.v for x in o.tags}
                if O.classify(t):
                    w.add(o.replace(tags=way_tags(t)))
                    cnt["ways"] += 1
            elif o.is_node():
                if keep_node(o.tags):
                    w.add(o)
                    cnt["nodes"] += 1
            elif o.tags.get("type") in ("restriction", "enforcement"):
                w.add(o)
                cnt["relations"] += 1
    tmp.rename(dst)
    return dict(cnt, bbox=bbox)


def download(url, dst):
    tmp = dst.with_suffix(".part")
    cmd = ["curl", "-sSfL", "--retry", "8", "--retry-all-errors", "--retry-delay", "15", "--speed-limit", "2000", "--speed-time", "120", "-C", "-", "-o", str(tmp), url]
    for attempt in range(6):
        if subprocess.run(cmd).returncode == 0:
            tmp.rename(dst)
            return
        time.sleep(20)
    raise RuntimeError(f"download failed: {url}")


def cmd_fetch(a):
    work = Path(a.work)
    dl, filt = work / "dl", work / "filt"
    dl.mkdir(parents=True, exist_ok=True)
    filt.mkdir(parents=True, exist_ok=True)
    states = a.states.split(",") if a.states else STATES
    todo = [s for s in states if not (filt / f"{s}.json").exists()]
    log(f"{len(states) - len(todo)} states done, {len(todo)} to fetch")

    def one(s):
        raw = dl / f"{s}-{DATE}.osm.pbf"
        while free_gb(work) < MIN_FREE_GB + 1.6:
            log(f"{s}: waiting for disk ({free_gb(work):.1f} GB free)")
            time.sleep(60)
        t0 = time.time()
        if not raw.exists():
            download(URL.format(s=s, d=DATE), raw)
        t1 = time.time()
        size = raw.stat().st_size
        out = filt / f"{s}.osm.pbf"
        # in its own process: pyosmium holds the GIL, and the other workers keep downloading
        r = subprocess.run([sys.executable, __file__, "filter-one", str(raw), str(out)], capture_output=True, text=True)
        if r.returncode:
            raise RuntimeError(f"{s}: filter failed\n{r.stderr[-2000:]}")
        info = json.loads(r.stdout.strip().splitlines()[-1])
        info.update(state=s, date=DATE, source_bytes=size, filtered_bytes=out.stat().st_size, download_s=round(t1 - t0), filter_s=round(time.time() - t1))
        (filt / f"{s}.json").write_text(json.dumps(info))
        if not a.keep_raw:
            raw.unlink()
        log(f"{s}: {size / 1e6:.0f} MB -> {info['filtered_bytes'] / 1e6:.0f} MB, download {info['download_s']} s, filter {info['filter_s']} s, {free_gb(work):.1f} GB free")

    failed = []
    with ThreadPoolExecutor(a.jobs) as ex:
        futs = {s: ex.submit(one, s) for s in todo}
        for s, f in futs.items():
            try:
                f.result()
            except Exception as e:  # noqa: BLE001  (report every state that failed, at the end)
                log(f"{s}: FAILED {e}")
                failed.append(s)
    if failed:
        raise SystemExit(f"failed: {' '.join(failed)}")
    log("fetch done")


# ---------------------------------------------------------------- 2. which nodes survive

def read_topology(path, index=None):
    """One filtered extract -> (way ids, refs per way, direction, complete?, refs, blocking node ids). With `index`, also saves the
    ways' ids, bounding boxes and node ids there, which is what `select_ways` reads."""
    nodes, blocked = array("q"), array("q")
    ids, nref, dirs, refs, bbox = array("q"), array("i"), array("b"), array("q"), array("i")
    for o in osmium.FileProcessor(str(path), osmium.osm.NODE | osmium.osm.WAY).with_locations("flex_mem"):
        if o.is_node():
            nodes.append(o.id)
            if len(o.tags) and O.blocks_cars(o.tags):
                blocked.append(o.id)
        else:
            kind = O.classify({x.k: x.v for x in o.tags})
            if kind is None or len(o.nodes) < 2:
                continue
            r, xs, ys = [], [], []
            for nd in o.nodes:
                r.append(nd.ref)
                loc = nd.location
                if loc.valid():
                    xs.append(loc.x); ys.append(loc.y)
            ids.append(o.id); nref.append(len(r)); dirs.append(kind[3]); refs.extend(r)
            bbox.extend((min(xs), min(ys), max(xs), max(ys)) if xs else (0, 0, -1, -1))
    if index is not None:
        index.mkdir(parents=True, exist_ok=True)
        for name, v, dt in (("ids", ids, np.int64), ("nref", nref, np.int32), ("refs", refs, np.int64), ("bbox", bbox, np.int32)):
            np.save(index / f"{name}.npy", np.frombuffer(v, dt))
    del bbox
    nodes = np.frombuffer(nodes, np.int64)
    ids, nref, dirs = np.frombuffer(ids, np.int64), np.frombuffer(nref, np.int32), np.frombuffer(dirs, np.int8)
    refs = np.load(index / "refs.npy", mmap_mode="r") if index is not None else np.frombuffer(refs, np.int64)
    ns = np.sort(nodes)
    del nodes
    ok = ns[np.minimum(np.searchsorted(ns, refs), len(ns) - 1)] == refs if len(ns) else np.zeros(len(refs), bool)
    complete = np.logical_and.reduceat(ok, np.cumsum(nref) - nref) if len(ids) else np.zeros(0, bool)
    return ids, nref, dirs, complete, refs, np.frombuffer(blocked, np.int64)


def index_state(work, s):
    """read_topology of one state, saved under <work>/index/<state>/ (once)."""
    d = Path(work) / "index" / s
    if (d / "done").exists():
        return
    t0 = time.time()
    ids, nref, dirs, complete, refs, blocked = read_topology(Path(work) / "filt" / f"{s}.osm.pbf", d)
    for name, v in (("dirs", dirs), ("complete", complete), ("blocked", blocked)):
        np.save(d / f"{name}.npy", v)
    (d / "done").write_text("")
    log(f"{s}: {len(ids)} ways, {int((~complete).sum())} incomplete here, {time.time() - t0:.0f} s")


def load_topology(work, s):
    d = Path(work) / "index" / s
    return tuple(np.load(d / f"{n}.npy", mmap_mode="r" if n == "refs" else None) for n in ("ids", "nref", "dirs", "complete", "refs", "blocked"))


def survivors(parts, min_island=MIN_ISLAND):
    """parts: [(is_island_state, read_topology(...))]. -> (sorted node ids, component of each, stats): the nodes engine.build would keep."""
    from scipy.sparse import coo_matrix  # noqa: PLC0415
    from scipy.sparse.csgraph import connected_components  # noqa: PLC0415
    st = {}
    all_ids, all_complete, taken = [], [], None
    # de-duplicate ways by id (an extract holds the ways that cross its border in full): the first complete copy wins
    cat_ids = np.concatenate([p[1][0] for p in parts])
    cat_complete = np.concatenate([p[1][3] for p in parts])
    cat_island = np.concatenate([np.full(len(p[1][0]), p[0]) for p in parts])
    order = np.lexsort((~cat_complete, cat_ids))
    first = np.ones(len(order), bool)
    first[1:] = cat_ids[order][1:] != cat_ids[order][:-1]
    win = np.zeros(len(order), bool)
    win[order[first]] = True
    st["ways_incomplete_in_every_extract"] = int((win & ~cat_complete).sum())
    win &= cat_complete
    st["ways"] = int(win.sum())
    del cat_ids, cat_complete, cat_island, order, first
    refs = np.empty(int(np.concatenate([p[1][1] for p in parts])[win].sum(dtype=np.int64)), np.int64)
    off, at, nref_l, dir_l, isl_l, blocked = 0, 0, [], [], [], []
    for i, (island, (ids, nref, dirs, complete, part_refs, bl)) in enumerate(parts):
        k = win[off:off + len(ids)]
        off += len(ids)
        sel = part_refs[np.repeat(k, nref)]
        refs[at:at + len(sel)] = sel
        at += len(sel)
        del sel, part_refs
        nref_l.append(nref[k]); dir_l.append(dirs[k]); isl_l.append(np.full(int(k.sum()), island))
        blocked.append(bl)
        parts[i] = None
    assert at == len(refs)
    nref, wdir, wisl = np.concatenate(nref_l).astype(np.int64), np.concatenate(dir_l), np.concatenate(isl_l)
    blocked = np.unique(np.concatenate(blocked))
    wstart = np.cumsum(nref) - nref
    wend = wstart + nref
    st["way_node_refs"] = len(refs)
    s = np.sort(refs)
    shared = np.unique(s[1:][s[1:] == s[:-1]])
    del s
    is_g = np.zeros(len(refs), bool)
    bar = np.zeros(len(refs), bool)
    for c0 in range(0, len(refs), 1 << 24):
        r = refs[c0:c0 + (1 << 24)]
        if len(shared):
            is_g[c0:c0 + len(r)] = shared[np.minimum(np.searchsorted(shared, r), len(shared) - 1)] == r
        if len(blocked):
            bar[c0:c0 + len(r)] = blocked[np.minimum(np.searchsorted(blocked, r), len(blocked) - 1)] == r
    del shared
    is_g[wstart] = True
    is_g[wend - 1] = True
    is_g |= bar
    P = np.flatnonzero(is_g)
    del is_g
    last = np.zeros(len(refs), bool)
    last[wend - 1] = True
    keep = ~last[P[:-1]]
    pa, pb = P[:-1][keep], P[1:][keep]
    del P, last, keep
    pw = (np.searchsorted(wstart, pa, "right") - 1)
    pd, pisl = wdir[pw], wisl[pw]
    del pw
    ga, gb = refs[pa], refs[pb]
    ba, bb = bar[pa], bar[pb]
    del refs, bar, pa, pb
    nodes = np.unique(np.concatenate([ga[~ba], gb[~bb]]))
    n = len(nodes)
    ua, ub = np.searchsorted(nodes, ga).astype(np.int64), np.searchsorted(nodes, gb).astype(np.int64)
    del ga, gb
    na = int(ba.sum())
    ua[ba] = n + np.arange(na)
    ub[bb] = n + na + np.arange(int(bb.sum()))
    N0 = n + na + int(bb.sum())
    del ba, bb
    f, b = pd >= 0, pd <= 0
    src = np.concatenate([ua[f], ub[b]]).astype(np.int32)
    tgt = np.concatenate([ub[f], ua[b]]).astype(np.int32)
    island_node = np.zeros(N0, bool)
    island_node[ua[pisl]] = True
    island_node[ub[pisl]] = True
    del ua, ub, f, b, pd, pisl
    k = src != tgt
    src, tgt = src[k], tgt[k]
    st["graph_nodes_before"], st["edges_before"] = N0, len(src)
    A = coo_matrix((np.ones(len(src), np.int8), (src, tgt)), shape=(N0, N0)).tocsr()
    del src, tgt, k
    ncomp, lab = connected_components(A, directed=True, connection="strong")
    del A
    size = np.bincount(lab, minlength=ncomp)
    big = int(np.argmax(size))
    kept_labels = [big]
    if island_node.any():
        isl = np.unique(lab[island_node])
        kept_labels += [int(x) for x in isl[size[isl] >= min_island] if x != big]
    st["components"], st["kept_components"], st["largest_nodes"] = int(ncomp), len(kept_labels), int(size[big])
    st["island_components"] = sorted((int(size[x]) for x in kept_labels[1:]), reverse=True)
    comp_of = np.full(ncomp, -1, np.int32)
    comp_of[kept_labels] = np.arange(len(kept_labels), dtype=np.int32)
    c = comp_of[lab[:n]]
    ok = c >= 0
    return nodes[ok], c[ok], st


def cmd_scc(a):
    work = Path(a.work)
    out = work / a.out
    if (out / "kept_ids.npy").exists():
        log("scc already done")
        return
    need_disk(work, 0.8)
    states = a.states.split(",") if a.states else STATES
    for s in states:
        if not (work / "filt" / f"{s}.json").exists():
            raise SystemExit(f"{s} is not fetched")

    def one(s):  # a process per state: the reading is Python-bound
        if subprocess.run(["nice", sys.executable, __file__, "index-one", str(work), s]).returncode:
            raise SystemExit(f"{s}: reading the extract failed")

    with ThreadPoolExecutor(a.jobs) as ex:
        list(ex.map(one, sorted(states, key=lambda s: -(work / "filt" / f"{s}.osm.pbf").stat().st_size)))
    parts = [(s in ISLAND_STATES, load_topology(work, s)) for s in states]
    ids, comp, st = survivors(parts)
    out.mkdir(parents=True, exist_ok=True)
    np.save(out / "kept_comp.npy", comp)
    np.save(out / "kept_ids.npy", ids)
    (out / "scc.json").write_text(json.dumps({**st, "states": states, "kept_nodes": len(ids)}, indent=1))
    log(json.dumps(st))


# ---------------------------------------------------------------- 3. one block

def tile_bounds(z, x, y):
    n = 2 ** z
    lat = lambda yy: float(np.degrees(np.arctan(np.sinh(np.pi * (1 - 2 * yy / n)))))  # noqa: E731
    return x / n * 360 - 180, lat(y + 1), (x + 1) / n * 360 - 180, lat(y)


def block_box(x, y):
    w, s, e, n = tile_bounds(BLOCK_Z, x, y)
    return w - MARGIN, s - MARGIN, e + MARGIN, n + MARGIN


def overlaps(a, b):
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3]


def select_ways(indexes, box):
    """Ids (sorted) of the car ways whose bounding box touches `box`, the ways that share a node with those, and the ways that share a
    node with those. `indexes`: the per-state folders `read_topology` saved."""
    x0, y0, x1, y1 = (int(v * 1e7) for v in box)
    parts = []
    for d in indexes:
        ids, nref, bb = np.load(d / "ids.npy"), np.load(d / "nref.npy").astype(np.int64), np.load(d / "bbox.npy").reshape(-1, 4)
        sel = (bb[:, 0] <= x1) & (bb[:, 2] >= x0) & (bb[:, 1] <= y1) & (bb[:, 3] >= y0)
        parts.append([ids, nref, sel, np.load(d / "refs.npy", mmap_mode="r"), np.cumsum(nref) - nref])
    for _ in range(2):
        near = [p[3][np.repeat(p[2], p[1])] for p in parts]
        near = np.unique(np.concatenate(near)) if near else np.zeros(0, np.int64)
        if not len(near):
            return np.zeros(0, np.int64)
        for p in parts:
            refs = p[3]
            hit = np.zeros(len(refs), bool)
            for c in range(0, len(refs), 1 << 22):
                r = refs[c:c + (1 << 22)]
                hit[c:c + len(r)] = near[np.minimum(np.searchsorted(near, r), len(near) - 1)] == r
            if len(p[0]):
                p[2] = p[2] | np.logical_or.reduceat(hit, p[4])
    return np.unique(np.concatenate([p[0][p[2]] for p in parts])) if parts else np.zeros(0, np.int64)


def read_raw(files, way_ids, box):
    """engine.build's Raw for the selected ways of several extracts, each way and node once, ways in id order."""
    raw = O.Raw("US")
    wanted = set(way_ids.tolist())
    seen_nodes, seen_rel = set(), set()
    wide = (box[0] - 1, box[1] - 1, box[2] + 1, box[3] + 1)
    x0, y0, x1, y1 = (int(v * 1e7) for v in wide)
    far = set()
    for f in files:
        fp = osmium.FileProcessor(str(f), osmium.osm.NODE | osmium.osm.WAY | osmium.osm.RELATION).with_locations("flex_mem").with_filter(
            osmium.filter.EmptyTagFilter()).with_filter(osmium.filter.IdFilter(way_ids.tolist()).enable_for(osmium.osm.WAY))
        for o in fp:
            if o.is_way():
                if o.id in wanted and all(nd.location.valid() for nd in o.nodes):
                    before = len(raw.ways)
                    raw.way(o)
                    if len(raw.ways) > before:
                        wanted.discard(o.id)
                        for nd in o.nodes:  # a long way can leave the area whose nodes are read below
                            if not (x0 <= nd.location.x <= x1 and y0 <= nd.location.y <= y1):
                                far.add(nd.ref)
            elif o.is_node():
                loc = o.location
                if o.id not in seen_nodes and x0 <= loc.x <= x1 and y0 <= loc.y <= y1:
                    seen_nodes.add(o.id)
                    raw.node(o)
            elif o.id not in seen_rel:
                seen_rel.add(o.id)
                raw.relation(o)
    far -= seen_nodes
    if far or raw.way_nodeh:
        for f in files:
            if not far:
                break
            for o in osmium.FileProcessor(str(f), osmium.osm.NODE).with_filter(osmium.filter.EmptyTagFilter()):
                if o.id in far:
                    far.discard(o.id)
                    raw.node(o)
    # way-id order, whatever order the extracts gave: barrier copies and edge ordinals are numbered in way order
    ids = np.fromiter((w[0] for w in raw.ways), np.int64, len(raw.ways))
    order = np.argsort(ids, kind="stable")
    n = np.fromiter((w[1] for w in raw.ways), np.int64, len(raw.ways))
    start = np.cumsum(n) - n
    new_start = np.cumsum(n[order]) - n[order]
    idx = np.repeat(start[order] - new_start, n[order]) + np.arange(int(n.sum()))
    for name, code in (("refs", "q"), ("xs", "i"), ("ys", "i")):
        a = np.frombuffer(getattr(raw, name), np.int64 if code == "q" else np.int32)[idx]
        b = array(code)
        b.frombytes(a.tobytes())
        setattr(raw, name, b)
    rank = np.empty(len(order), np.int64)
    rank[order] = np.arange(len(order))
    raw.way_nodeh = {int(rank[wi]): [(int(p - start[wi] + new_start[rank[wi]]), c) for p, c in lst] for wi, lst in raw.way_nodeh.items()}
    raw.ways = [raw.ways[i] for i in order.tolist()]
    return raw


def timezone_of():
    from timezonefinder import TimezoneFinder  # noqa: PLC0415
    tf = TimezoneFinder()

    def zones(latlon_e7):
        """The zone most of the cell's roads are in, asked at up to 15 of its nodes spread through the cell (the sea has no roads)."""
        votes = Counter()
        for la, lo in latlon_e7[::max(1, len(latlon_e7) // 15)][:15] / 1e7:
            z = tf.timezone_at(lng=float(lo), lat=float(la))
            if z and not z.startswith("Etc/"):
                votes[z] += 1
        return [votes.most_common(1)[0][0] if votes else ZONE_FALLBACK]
    return zones


def build_block(work, x, y, sccdir, cells_name, date_stamp=BUILT_AT):
    import cells_v1 as C  # noqa: PLC0415
    work = Path(work)
    out, done = work / cells_name, work / cells_name / "blocks" / f"{x}_{y}.json"
    t0 = time.time()
    meta_states = json.loads((work / sccdir / "scc.json").read_text())["states"]
    box = block_box(x, y)
    near = [s for s in meta_states if overlaps(json.loads((work / "filt" / f"{s}.json").read_text())["bbox"], box)]
    files = [work / "filt" / f"{s}.osm.pbf" for s in near]
    info = {"x": x, "y": y, "cells": [], "nodes": 0, "edges": 0}
    ways = select_ways([work / "index" / s for s in near], box) if near else np.zeros(0, np.int64)
    # an extract's header box can be much larger than its roads: read only the ones that hold a selected way
    files = [f for f, s in zip(files, near) if np.isin(np.load(work / "index" / s / "ids.npy"), ways).any()]
    t1 = time.time()
    g = None
    if len(ways):
        raw = read_raw(files, ways, box)
        t2 = time.time()
        if raw.ways:
            ids = np.load(work / sccdir / "kept_ids.npy", mmap_mode="r")
            comp = np.load(work / sccdir / "kept_comp.npy", mmap_mode="r")
            refs = np.unique(np.frombuffer(raw.refs, np.int64))
            j = np.minimum(np.searchsorted(ids, refs), len(ids) - 1)
            j = j[ids[j] == refs]
            keep = (np.array(ids[j]), np.array(comp[j]).astype(np.int64))
            del ids, comp, refs
            if len(keep[0]):
                g = G.assemble(raw, keep=keep)
    if g is not None and g.m:
        restr, rst = restrict.resolve(raw, g)
        tmpdir = work / "tmp"
        tmpdir.mkdir(exist_ok=True)
        gpath = tmpdir / f"block_{x}_{y}.graph"
        write.write(gpath, raw, g, restr, dict(region=f"us-6-{x}-{y}", built_at=date_stamp, osm_timestamp=DATE, builder="engine.build 0.1.0 (WW-20)",
                                               timezones=[ZONE_FALLBACK], country="US"))
        del raw, g, restr
        t3 = time.time()
        whole = C.Whole(gpath)
        dup, ordinal = whole.edge_key_report()
        stats = {"written": 0, "unchanged": 0}
        tz = timezone_of()
        for name, (zoom, cutoff) in C.LEVELS.items():
            sh = zoom - BLOCK_Z
            own = lambda tx, ty, sh=sh: (tx >> sh, ty >> sh) == (x, y)  # noqa: E731
            mask = np.ones(whole.m, bool) if cutoff is None else whole.e["rc"] <= cutoff
            if not mask.any():
                continue
            info["cells"] += C.build_level(whole, mask, name, zoom, out, ordinal, {}, stats, own=own, timezones=tz, shapes=False)
        loc = [c for c in info["cells"] if c["level"] == "local"]
        info.update(nodes=sum(c["nodes"] for c in loc), edges=sum(c["edges"] for c in loc), graph_nodes=whole.n, graph_edges=whole.m,
                    graph_bytes=gpath.stat().st_size, seconds_select=round(t1 - t0), seconds_read=round(t2 - t1), seconds_assemble=round(t3 - t2),
                    seconds_cells=round(time.time() - t3))
        del whole
        gpath.unlink()
    import resource  # noqa: PLC0415
    info.update(seconds=round(time.time() - t0), peak_rss_mb=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20))
    done.parent.mkdir(parents=True, exist_ok=True)
    done.with_suffix(".part").write_text(json.dumps(info, separators=(",", ":")))
    done.with_suffix(".part").rename(done)
    return info


def blocks_for(work, states):
    """The zoom-6 tiles that any of the states' header boxes touch."""
    boxes = [(json.loads((Path(work) / "filt" / f"{s}.json").read_text())) for s in states]
    out = []
    for x in range(2 ** BLOCK_Z):
        for y in range(2 ** BLOCK_Z):
            hit = [b for b in boxes if overlaps(b["bbox"], block_box(x, y))]
            if hit:
                out.append((x, y))
    return out


def cmd_cells(a):
    work = Path(a.work)
    states = json.loads((work / a.scc / "scc.json").read_text())["states"]
    todo = [b for b in blocks_for(work, states) if not (work / a.out / "blocks" / f"{b[0]}_{b[1]}.json").exists()]
    if a.only:
        only = {tuple(int(v) for v in s.split("/")) for s in a.only.split(",")}
        todo = [b for b in todo if b in only]
    # largest first (by road nodes of the ways whose box touches the tile): the block that needs the most memory runs while nothing is queued behind it
    weight = dict.fromkeys(todo, 0)
    for s in states:
        d = work / "index" / s
        nref, bb = np.load(d / "nref.npy"), np.load(d / "bbox.npy").reshape(-1, 4)
        for b in todo:
            x0, y0, x1, y1 = (int(v * 1e7) for v in block_box(*b))
            weight[b] += int(nref[(bb[:, 0] <= x1) & (bb[:, 2] >= x0) & (bb[:, 1] <= y1) & (bb[:, 3] >= y0)].sum(dtype=np.int64))
    for b in [b for b in todo if not weight[b]]:  # sea and other countries inside a state's header box: nothing to build
        f = work / a.out / "blocks" / f"{b[0]}_{b[1]}.json"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(json.dumps({"x": b[0], "y": b[1], "cells": []}))
    todo = [b for b in todo if weight[b]]
    todo.sort(key=lambda b: -weight[b])
    log(f"{len(todo)} blocks to build, {a.jobs} at a time, {free_gb(work):.1f} GB free; largest: {[(b, weight[b]) for b in todo[:6]]}")

    def one(b):
        while free_gb(work) < MIN_FREE_GB + 1.0:
            log(f"block {b}: waiting for disk ({free_gb(work):.1f} GB free)")
            time.sleep(60)
        r = subprocess.run(["nice", sys.executable, __file__, "block-one", "--work", str(work), "--scc", a.scc, "--out", a.out, str(b[0]), str(b[1])],
                           capture_output=True, text=True)
        f = work / a.out / "blocks" / f"{b[0]}_{b[1]}.json"
        if r.returncode or not f.exists():
            log(f"block {b}: FAILED rc {r.returncode}\n{r.stderr[-3000:]}")
            return b
        i = json.loads(f.read_text())
        log(f"block {b}: {len(i['cells'])} cells, {i['edges']} edges, {i['seconds']} s, {i['peak_rss_mb']} MB peak, {free_gb(work):.1f} GB free")
        return None

    with ThreadPoolExecutor(a.jobs) as ex:
        failed = [b for b in ex.map(one, todo) if b]
    if failed:
        raise SystemExit(f"failed blocks: {failed}")
    log("cells done")


# ---------------------------------------------------------------- 4. the index

SLIM = ("key", "level", "zoom", "x", "y", "nodes", "edges", "border", "raw", "raw_sha256", "size", "sha256")


def border_targets(cells_dir, row):
    """(cells.json keys the border edges of a cell point at, target node keys grouped by those)."""
    from cells_v1 import unpack  # noqa: PLC0415
    meta, a = unpack(lzma.decompress((Path(cells_dir) / f"{row['key']}.cell.xz").read_bytes()))
    return a["b_cell"], a["b_osm"], a["n_osm"]


def check_borders(cells_dir, rows):
    """Every border edge's target cell must exist, and that cell must hold the target node. -> stats"""
    have = {(r["level"], r["x"], r["y"]): r for r in rows}
    wanted = {}  # target cell -> list of arrays of node keys
    nodes_checked = border = missing_cells = 0
    bad_cells = []
    for r in rows:
        bc, bk, _ = border_targets(cells_dir, r)
        border += len(bc)
        for t in np.unique(bc):
            k = (r["level"], int(t) >> 16, int(t) & 0xFFFF)
            if k not in have:
                missing_cells += int((bc == t).sum())
                bad_cells.append((r["key"], k))
            else:
                wanted.setdefault(k, []).append(np.unique(bk[bc == t]))
    missing_nodes = 0
    bad_nodes = []
    for k, arrs in wanted.items():
        _, _, own = border_targets(cells_dir, have[k])
        keys = np.unique(np.concatenate(arrs))
        nodes_checked += len(keys)
        miss = keys[~np.isin(keys, own)]
        missing_nodes += len(miss)
        if len(miss):
            bad_nodes.append((have[k]["key"], miss[:5].tolist()))
    return {"border_edges": border, "border_edges_without_target_cell": missing_cells, "target_nodes_checked": nodes_checked,
            "target_nodes_missing": missing_nodes, "examples": [str(v) for v in (bad_cells[:5] + bad_nodes[:5])]}


def cmd_index(a):
    work = Path(a.work)
    out = work / a.out
    states = json.loads((work / a.scc / "scc.json").read_text())["states"]
    blocks = blocks_for(work, states)
    cells, missing = [], []
    for x, y in blocks:
        f = out / "blocks" / f"{x}_{y}.json"
        if f.exists():
            cells += json.loads(f.read_text())["cells"]
        else:
            missing.append((x, y))
    if missing:
        raise SystemExit(f"{len(missing)} blocks are not built yet: {missing[:10]}")
    order = {"local": 0, "mid": 1, "hw": 2}
    cells.sort(key=lambda c: (order[c["level"]], c["x"], c["y"]))
    keys = [c["key"] for c in cells]
    assert len(keys) == len(set(keys)), "a cell was written by two blocks"
    import cells_v1 as C  # noqa: PLC0415
    loc = [c for c in cells if c["level"] == "local"]
    index = {"format": "lowbridge-cells", "format_major": C.MAJOR, "format_minor": C.MINOR,
             "graph": {"built_at": BUILT_AT, "version": "1.4", "country": "US", "osm_date": DATE,
                       "nodes": sum(c["nodes"] for c in loc), "edges": sum(c["edges"] for c in loc)},
             "levels": {k: {"zoom": z, "max_road_class": c} for k, (z, c) in C.LEVELS.items()},
             "cells": [{k: c[k] for k in SLIM} for c in cells]}
    body = json.dumps(index, separators=(",", ":"))
    (out / "cells.json").write_text(body)
    log(f"cells.json: {len(cells)} cells, {len(body) / 1e6:.2f} MB")
    if not a.no_check:
        st = check_borders(out, cells)
        (out / "borders.json").write_text(json.dumps(st, indent=1))
        log(json.dumps(st))
        if st["border_edges_without_target_cell"] or st["target_nodes_missing"]:
            raise SystemExit("border check FAILED")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fetch"); f.add_argument("--work", required=True); f.add_argument("--states"); f.add_argument("--jobs", type=int, default=3); f.add_argument("--keep-raw", action="store_true", help="do not delete the downloads (for a reference build)")
    f = sub.add_parser("filter-one"); f.add_argument("src"); f.add_argument("dst")
    f = sub.add_parser("scc"); f.add_argument("--work", required=True); f.add_argument("--states"); f.add_argument("--out", default="scc"); f.add_argument("--jobs", type=int, default=3)
    f = sub.add_parser("index-one"); f.add_argument("work"); f.add_argument("state")
    for name in ("cells", "block-one", "index"):
        f = sub.add_parser(name)
        f.add_argument("--work", required=True); f.add_argument("--scc", default="scc"); f.add_argument("--out", default="cells")
        if name == "cells":
            f.add_argument("--jobs", type=int, default=2); f.add_argument("--only", help="only these zoom-6 tiles, e.g. 17/25,18/25")
        if name == "block-one":
            f.add_argument("x", type=int); f.add_argument("y", type=int)
        if name == "index":
            f.add_argument("--no-check", action="store_true")
    a = p.parse_args()
    if a.cmd == "filter-one":
        print(json.dumps(filter_extract(a.src, a.dst)))
    elif a.cmd == "index-one":
        index_state(a.work, a.state)
    elif a.cmd == "block-one":
        build_block(a.work, a.x, a.y, a.scc, a.out)
    else:
        {"fetch": cmd_fetch, "scc": cmd_scc, "cells": cmd_cells, "index": cmd_index}[a.cmd](a)


if __name__ == "__main__":
    main()
