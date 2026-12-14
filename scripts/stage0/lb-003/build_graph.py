"""LB-003 step 1: North Carolina OSM .pbf -> drivable directed road graph,
exported once as a binary CSR file (forward + reverse) for Swift and Python.

Usage:
  uv run --with scipy python -I build_graph.py <region.osm.pbf> <out_dir>

Graph definition
- Ways kept: highway in KEEP (motorway, trunk, primary, secondary, tertiary,
  their *_link, unclassified, residential, living_street). `service` is
  EXCLUDED (driveways / parking aisles; not needed for a speed benchmark).
  Dropped if access/motor_vehicle/motorcar in {no, private} or area=yes.
- Direction: oneway=yes/true/1 -> forward only; oneway=-1/reverse -> reverse only;
  oneway=no -> both; otherwise implied oneway for highway=motorway and
  junction=roundabout/circular; everything else both ways.
- Speed: parsed `maxspeed` ("NN mph" converted; a bare number is also taken as
  mph -- OSM convention says km/h, but in a US extract bare values are mph in
  practice; 194 ways); else DEFAULT_MPH[highway] (US/NC-style defaults).
- Geometry is compressed: graph nodes = OSM nodes shared by >= 2 kept ways
  (or used twice in one way) plus way endpoints. An edge = the polyline between
  consecutive graph nodes on one way; weight = sum(haversine length)/speed,
  rounded to integer milliseconds (min 1). Self-loops dropped, parallel edges
  deduplicated keeping the minimum weight.
- Largest strongly connected component kept; nodes renumbered in Morton (Z)
  order of lon/lat for memory locality.

Binary file graph.bin (little-endian):
  char[4] "LBG1"; uint32 version=1; uint32 n; uint32 m;
  uint32 fwd_off[n+1]; uint32 fwd_tgt[m]; uint32 fwd_w[m];   (w in ms)
  uint32 rev_off[n+1]; uint32 rev_tgt[m]; uint32 rev_w[m];
  float32 lat[n]; float32 lon[n]
"""
import json
import os
import re
import sys
import time

import numpy as np
import osmium
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components

R = 6371008.8
MPH = 1.609344
DEFAULT_MPH = {
    "motorway": 65, "motorway_link": 45,
    "trunk": 55, "trunk_link": 35,
    "primary": 45, "primary_link": 30,
    "secondary": 45, "secondary_link": 30,
    "tertiary": 35, "tertiary_link": 25,
    "unclassified": 35, "residential": 25, "living_street": 10,
}
KEEP = set(DEFAULT_MPH)
NO = {"no", "private"}


def parse_maxspeed(v):
    if v is None:
        return None, "missing"
    v = v.strip().lower()
    m = re.match(r"^(\d+(?:\.\d+)?)\s*(mph|km/h|kmh|kph)?$", v)
    if not m:
        return None, "unparsed"
    s = float(m.group(1))
    kind = "mph" if m.group(2) == "mph" else ("bare" if m.group(2) is None else "kmh")
    if m.group(2) in ("mph", None):  # US extract: bare numbers are mph in practice
        s *= MPH
    if not (5 <= s <= 150):
        return None, "out_of_range"
    return s, kind


def main(pbf, out_dir):
    os.makedirs(out_dir, exist_ok=True)
    t0 = time.perf_counter()
    refs, lons, lats = [], [], []
    way_start, way_dir, way_kmh = [], [], []
    ms_stats = {}
    hw_count = {}
    n_seen = 0
    fp = (osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY)
          .with_locations("flex_mem")
          .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
          .with_filter(osmium.filter.KeyFilter("highway")))
    for w in fp:
        n_seen += 1
        t = w.tags
        hw = t.get("highway")
        if hw not in KEEP:
            continue
        if t.get("access") in NO or t.get("motor_vehicle") in NO or t.get("motorcar") in NO:
            continue
        if t.get("area") == "yes":
            continue
        ow = t.get("oneway")
        if ow in ("yes", "true", "1"):
            d = 1
        elif ow in ("-1", "reverse"):
            d = -1
        elif ow == "no":
            d = 0
        elif hw == "motorway" or t.get("junction") in ("roundabout", "circular"):
            d = 1
        else:
            d = 0
        kmh, kind = parse_maxspeed(t.get("maxspeed"))
        ms_stats[kind] = ms_stats.get(kind, 0) + 1
        if kmh is None:
            kmh = DEFAULT_MPH[hw] * MPH
        nds = w.nodes
        if len(nds) < 2:
            continue
        ok = True
        r_, x_, y_ = [], [], []
        for nd in nds:
            loc = nd.location
            if not loc.valid():
                ok = False
                break
            r_.append(nd.ref); x_.append(loc.lon); y_.append(loc.lat)
        if not ok:
            continue
        way_start.append(len(refs)); way_dir.append(d); way_kmh.append(kmh)
        refs.extend(r_); lons.extend(x_); lats.extend(y_)
        hw_count[hw] = hw_count.get(hw, 0) + 1
    t_parse = time.perf_counter() - t0
    print(f"parsed {n_seen} highway ways, kept {len(way_start)}, refs {len(refs)} in {t_parse:.1f}s", flush=True)

    refs = np.asarray(refs, np.int64); lons = np.asarray(lons); lats = np.asarray(lats)
    way_start = np.asarray(way_start, np.int64); way_dir = np.asarray(way_dir, np.int8)
    way_kmh = np.asarray(way_kmh)
    nref = len(refs); nway = len(way_start)
    way_end = np.append(way_start[1:], nref)  # exclusive
    way_of = np.repeat(np.arange(nway), way_end - way_start)

    # graph nodes: used >= 2 times overall, or way endpoints
    uniq, inv, cnt = np.unique(refs, return_inverse=True, return_counts=True)
    is_g = cnt[inv] >= 2
    is_g[way_start] = True
    is_g[way_end - 1] = True

    # segment lengths (j -> j+1 within the same way)
    la1, lo1 = np.radians(lats[:-1]), np.radians(lons[:-1])
    la2, lo2 = np.radians(lats[1:]), np.radians(lons[1:])
    a = np.sin((la2 - la1) / 2) ** 2 + np.cos(la1) * np.cos(la2) * np.sin((lo2 - lo1) / 2) ** 2
    seg = 2 * R * np.arcsin(np.sqrt(np.minimum(a, 1.0)))
    seg[way_of[:-1] != way_of[1:]] = 0.0
    cum = np.concatenate([[0.0], np.cumsum(seg)])

    P = np.flatnonzero(is_g)
    same = way_of[P[:-1]] == way_of[P[1:]]
    pa, pb = P[:-1][same], P[1:][same]
    wid = way_of[pa]
    length = cum[pb] - cum[pa]
    w_ms = np.maximum(1, np.rint(length / (way_kmh[wid] / 3.6) * 1000.0)).astype(np.int64)
    ua, ub = inv[pa], inv[pb]  # compact ids into uniq
    d = way_dir[wid]
    fu = np.concatenate([ua[d >= 0], ub[d <= 0]])
    fv = np.concatenate([ub[d >= 0], ua[d <= 0]])
    fw = np.concatenate([w_ms[d >= 0], w_ms[d <= 0]])
    keep = fu != fv
    fu, fv, fw = fu[keep], fv[keep], fw[keep]

    # restrict to graph nodes
    gnodes = np.unique(np.concatenate([fu, fv]))
    remap = np.full(len(uniq), -1, np.int64); remap[gnodes] = np.arange(len(gnodes))
    fu, fv = remap[fu], remap[fv]
    first_pos = np.zeros(len(uniq), np.int64); first_pos[inv[::-1]] = np.arange(nref)[::-1]
    g_lat = lats[first_pos[gnodes]]; g_lon = lons[first_pos[gnodes]]
    n0 = len(gnodes)

    # dedupe parallel edges keeping min weight
    o = np.lexsort((fw, fv, fu))
    fu, fv, fw = fu[o], fv[o], fw[o]
    first = np.ones(len(fu), bool); first[1:] = (fu[1:] != fu[:-1]) | (fv[1:] != fv[:-1])
    n_parallel = int((~first).sum())
    fu, fv, fw = fu[first], fv[first], fw[first]
    m0 = len(fu)

    # largest SCC
    A = csr_matrix((np.ones(m0, np.int8), (fu, fv)), shape=(n0, n0))
    ncomp, lab = connected_components(A, directed=True, connection="strong")
    big = np.argmax(np.bincount(lab))
    inside = lab == big
    ek = inside[fu] & inside[fv]
    fu, fv, fw = fu[ek], fv[ek], fw[ek]
    old = np.flatnonzero(inside)
    g_lat, g_lon = g_lat[old], g_lon[old]

    # Morton order renumbering
    qx = ((g_lon - g_lon.min()) / (np.ptp(g_lon) + 1e-12) * 65535).astype(np.uint64)
    qy = ((g_lat - g_lat.min()) / (np.ptp(g_lat) + 1e-12) * 65535).astype(np.uint64)

    def spread(x):
        x = (x | (x << np.uint64(8))) & np.uint64(0x00FF00FF)
        x = (x | (x << np.uint64(4))) & np.uint64(0x0F0F0F0F)
        x = (x | (x << np.uint64(2))) & np.uint64(0x33333333)
        x = (x | (x << np.uint64(1))) & np.uint64(0x55555555)
        return x
    code = spread(qx) | (spread(qy) << np.uint64(1))
    order = np.argsort(code, kind="stable")  # new id -> index in 'old'
    newid = np.full(n0, -1, np.int64); newid[old[order]] = np.arange(len(old))
    fu, fv = newid[fu], newid[fv]
    g_lat, g_lon = g_lat[order], g_lon[order]
    n, m = len(old), len(fu)

    def csr(src, dst, w):
        o = np.lexsort((dst, src))
        off = np.zeros(n + 1, np.uint32)
        np.cumsum(np.bincount(src, minlength=n), out=off[1:])
        return off, dst[o].astype(np.uint32), w[o].astype(np.uint32)
    f_off, f_tgt, f_w = csr(fu, fv, fw)
    r_off, r_tgt, r_w = csr(fv, fu, fw)
    t_build = time.perf_counter() - t0

    path = os.path.join(out_dir, "graph.bin")
    with open(path, "wb") as f:
        f.write(b"LBG1"); f.write(np.array([1, n, m], "<u4").tobytes())
        for arr in (f_off, f_tgt, f_w, r_off, r_tgt, r_w):
            f.write(arr.astype("<u4").tobytes())
        f.write(g_lat.astype("<f4").tobytes()); f.write(g_lon.astype("<f4").tobytes())
    t_total = time.perf_counter() - t0

    deg = np.diff(f_off.astype(np.int64))
    stats = {
        "pbf": os.path.basename(pbf),
        "highway_ways_seen": n_seen, "ways_kept": nway, "way_node_refs": nref,
        "ways_by_class": hw_count, "maxspeed_tag_kinds": ms_stats,
        "osm_nodes_on_kept_ways": int(len(uniq)),
        "graph_nodes_before_scc": int(n0), "edges_before_scc": int(m0),
        "parallel_edges_dropped": n_parallel, "scc_count": int(ncomp),
        "nodes": int(n), "edges": int(m),
        "lcc_node_share": n / n0,
        "out_degree_mean": float(deg.mean()), "out_degree_max": int(deg.max()),
        "weight_ms_median": int(np.median(f_w)), "weight_ms_max": int(f_w.max()),
        "total_weight_ms": int(f_w.astype(np.int64).sum()),
        "file": path, "file_bytes": os.path.getsize(path),
        "parse_s": t_parse, "build_s_incl_parse": t_build, "total_s_incl_write": t_total,
    }
    with open(os.path.join(out_dir, "graph_stats.json"), "w") as f:
        json.dump(stats, f, indent=1)
    print(json.dumps(stats, indent=1))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
