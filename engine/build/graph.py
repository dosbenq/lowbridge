"""Pass 2: ways -> compressed directed graph (numpy), largest SCC, Morton order, CSR."""
import time
from types import SimpleNamespace

import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components

from . import profile

NONE = 0xFFFFFFFF
R = 6371008.8
FERRY_BOARD_S = 20 * 60  # waiting for the next sailing plus loading, added once per boarding (graph.md, ferry edges)


def _spread(x):
    x = (x | (x << np.uint64(8))) & np.uint64(0x00FF00FF)
    x = (x | (x << np.uint64(4))) & np.uint64(0x0F0F0F0F)
    x = (x | (x << np.uint64(2))) & np.uint64(0x33333333)
    return (x | (x << np.uint64(1))) & np.uint64(0x55555555)


def morton_order(x, y):
    qx = ((x - x.min()) / (np.ptp(x) + 1e-12) * 65535).astype(np.uint64)
    qy = ((y - y.min()) / (np.ptp(y) + 1e-12) * 65535).astype(np.uint64)
    return np.argsort(_spread(qx) | (_spread(qy) << np.uint64(1)), kind="stable")


def assemble(raw, elevation=None, fetch=False, keep=None):
    """`keep`: None keeps the largest strongly connected component of `raw`. A caller that builds one piece of a larger graph (WW-20)
    passes `(ids, comp)` instead: the sorted OSM ids of the nodes that survive in the whole graph and the component of each."""
    refs = np.frombuffer(raw.refs, np.int64)
    xs, ys = np.frombuffer(raw.xs, np.int32), np.frombuffer(raw.ys, np.int32)
    nref, nway = len(refs), len(raw.ways)
    c = list(zip(*raw.ways))
    wid, wn, wdir = (np.array(c[i], np.int64) for i in (0, 1, 2))
    wcls = np.array(c[3], np.uint8)
    fl_f, fl_b = np.array(c[4], np.int64), np.array(c[5], np.int64)
    spd_f, spd_b = np.array(c[6]), np.array(c[7])
    at_f, at_b, lb_f, lb_b = (np.array(c[i], np.int64) for i in (8, 9, 10, 11))
    wstart = np.cumsum(wn) - wn
    wend = wstart + wn
    way_of = np.repeat(np.arange(nway), wn)

    # graph nodes: OSM nodes on >= 2 kept ways (or twice in one way), way ends, blocking barriers
    uniq, inv, cnt = np.unique(refs, return_inverse=True, return_counts=True)
    is_g = cnt[inv] >= 2
    is_g[wstart] = True
    is_g[wend - 1] = True
    bar = np.isin(refs, np.fromiter(raw.blocked, np.int64, len(raw.blocked))) if raw.blocked else np.zeros(nref, bool)
    is_g |= bar

    # pieces between consecutive graph nodes of one way
    P = np.flatnonzero(is_g)
    same = way_of[P[:-1]] == way_of[P[1:]]
    pa, pb = P[:-1][same], P[1:][same]
    pw = way_of[pa]
    la, lo = np.radians(ys * 1e-7), np.radians(xs * 1e-7)
    a = np.sin((la[1:] - la[:-1]) / 2) ** 2 + np.cos(la[:-1]) * np.cos(la[1:]) * np.sin((lo[1:] - lo[:-1]) / 2) ** 2
    seg = 2 * R * np.arcsin(np.sqrt(np.minimum(a, 1.0)))
    seg[way_of[:-1] != way_of[1:]] = 0.0
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    plen = cum[pb] - cum[pa]
    wlen = cum[wend - 1] - cum[wstart]  # a ferry's tagged duration (negative speed, osm.py) -> average km/h over the way
    spd_f, spd_b = (np.where(s < 0, np.clip(wlen / np.maximum(-s, 1) * 3.6, 2, 60), s) for s in (spd_f, spd_b))

    # node ids: one per OSM node, except every piece end at a blocking barrier gets a private copy
    ua, ub = inv[pa].copy(), inv[pb].copy()
    n_osm = len(uniq)
    node_pos = [np.zeros(n_osm, np.int64)]
    node_pos[0][inv[::-1]] = np.arange(nref)[::-1]  # first position of each OSM node
    nbar = [np.zeros(n_osm, bool)]
    base = n_osm
    for u, pos in ((ua, pa), (ub, pb)):
        m = np.flatnonzero(bar[pos])
        u[m] = base + np.arange(len(m))
        node_pos.append(pos[m]); nbar.append(np.ones(len(m), bool))
        base += len(m)
    node_pos, nbar = np.concatenate(node_pos), np.concatenate(nbar)
    N0 = len(node_pos)

    # directed edges
    d = wdir[pw]
    pf, pbk = np.flatnonzero(d >= 0), np.flatnonzero(d <= 0)
    e_src = np.concatenate([ua[pf], ub[pbk]]); e_tgt = np.concatenate([ub[pf], ua[pbk]])
    e_p = np.concatenate([pf, pbk]); e_b = np.concatenate([np.zeros(len(pf), bool), np.ones(len(pbk), bool)])
    k = e_src != e_tgt
    e_src, e_tgt, e_p, e_b = e_src[k], e_tgt[k], e_p[k], e_b[k]

    if keep is None:  # largest strongly connected component
        A = csr_matrix((np.ones(len(e_src), np.int8), (e_src, e_tgt)), shape=(N0, N0))
        ncomp, lab = connected_components(A, directed=True, connection="strong")
        big = np.argmax(np.bincount(lab))
        in_graph = lab == big
    else:  # the decision was taken on the whole graph
        ncomp = 0
        lab = np.full(N0, -1, np.int64)
        ids, comp = keep
        if len(ids):
            j = np.minimum(np.searchsorted(ids, uniq), len(ids) - 1)
            hit = ids[j] == uniq
            lab[:n_osm][hit] = comp[j[hit]]
        if raw.blocked:
            lab[:n_osm][np.isin(uniq, np.fromiter(raw.blocked, np.int64, len(raw.blocked)))] = -1
        # a barrier copy is a dead end of one piece: it survives iff that piece is two-way and its other end survives
        both = wdir[pw] == 0
        for this, other in ((ua, ub), (ub, ua)):
            c = (this >= n_osm) & both & (other < n_osm)
            lab[this[c]] = lab[other[c]]
        in_graph = lab >= 0
    k = (lab[e_src] == lab[e_tgt]) & in_graph[e_src]
    n_before, m_before = len(np.unique(np.concatenate([e_src, e_tgt]))), len(e_src)
    e_src, e_tgt, e_p, e_b = e_src[k], e_tgt[k], e_p[k], e_b[k]
    old = np.flatnonzero(in_graph)
    nx, ny = xs[node_pos[old]], ys[node_pos[old]]
    old = old[morton_order(nx.astype(float), ny.astype(float))]
    newid = np.full(N0, -1, np.int64); newid[old] = np.arange(len(old))
    e_src, e_tgt = newid[e_src], newid[e_tgt]
    pos = node_pos[old]
    n = len(old)
    node_ref, node_xy = refs[pos], np.stack([ys[pos], xs[pos]], 1).astype("<i4")

    nf = np.zeros(n, np.uint16)
    if raw.nflags:
        keys = np.array(sorted(raw.nflags), np.int64)
        vals = np.array([raw.nflags[x] for x in keys], np.uint16)
        j = np.minimum(np.searchsorted(keys, node_ref), len(keys) - 1)
        nf = np.where(keys[j] == node_ref, vals[j], 0).astype(np.uint16)
    nf |= np.where(nbar[old], 16, 0).astype(np.uint16)

    # shape points, stored once per kept piece (shared by both directions)
    up = np.unique(e_p)
    gcnt = np.zeros(len(pa), np.int64)
    gcnt[up] = pb[up] - pa[up] - 1
    assert gcnt.max(initial=0) < 65536
    gstart = np.cumsum(gcnt) - gcnt
    gidx = np.repeat(pa + 1 - gstart, gcnt) + np.arange(gcnt.sum())
    geom = np.stack([ys[gidx], xs[gidx]], 1).astype("<i4")
    gfirst = np.where(gcnt > 0, gstart, NONE).astype(np.int64)

    # per-edge properties
    w = pw[e_p]
    spd = np.where(e_b, spd_b[w], spd_f[w])
    weight = np.maximum(1, np.rint(plen[e_p] / (spd / 3.6) * 1000)).astype(np.int64)
    boards = (wcls[w] == 255) & np.where(e_b, pb[e_p] == wend[w] - 1, pa[e_p] == wstart[w])  # piece where a ferry is entered
    weight += boards * FERRY_BOARD_S * 1000
    length_dm = np.rint(plen[e_p] * 10).astype(np.int64)
    attr = np.where(e_b, at_b[w], at_f[w])
    label = np.where(e_b, lb_b[w], lb_f[w])
    flags = np.where(e_b, fl_b[w], fl_f[w]) | e_b

    attrs, labels = raw.attrs, raw.labels
    if raw.way_nodeh:  # maxheight on a node of the piece: most restrictive wins
        over = {}
        for wi, lst in raw.way_nodeh.items():
            for p in range(np.searchsorted(pw, wi, "left"), np.searchsorted(pw, wi, "right")):
                for q, cm in lst:
                    if pa[p] <= q <= pb[p]:
                        over[p] = min(over.get(p, cm), cm)
        for e in np.flatnonzero(np.isin(e_p, np.fromiter(over, np.int64, len(over)))):
            it = list(attrs.items[attr[e]])
            it[0] = min(x for x in (it[0], over[e_p[e]]) if x)
            attr[e] = attrs.add(tuple(it))
    link = np.flatnonzero(flags & 2)
    for e in link:  # exit number from the node the ramp leaves
        j = raw.njref.get(int(node_ref[e_src[e]]))
        if j:
            it = list(labels.items[label[e]])
            it[3] = raw.pool.add(j)
            label[e] = labels.add(tuple(it))
    aflag = np.array([(1 << 8 if any(a[:7]) else 0) | (1 << 9 if a[9] else 0) for a in attrs.items], np.int64)
    flags = flags | aflag[attr]

    # sort by source -> edge ids
    o = np.lexsort((e_tgt, e_src))
    sel = lambda x: x[o]
    e_src, e_tgt, e_p, e_b, weight, length_dm, attr, label, flags = map(
        sel, (e_src, e_tgt, e_p, e_b, weight, length_dm, attr, label, flags))
    m = len(e_src)
    fwd_first = np.zeros(n + 1, np.int64)
    np.cumsum(np.bincount(e_src, minlength=n), out=fwd_first[1:])
    ro = np.argsort(e_tgt, kind="stable")
    rev_first = np.zeros(n + 1, np.int64)
    np.cumsum(np.bincount(e_tgt, minlength=n), out=rev_first[1:])

    e_w = w[o]
    t0 = time.perf_counter()
    dem = profile.Dem(elevation, xs, ys, fetch) if elevation else None
    t1 = time.perf_counter()
    deck = (fl_f & (1 << 5 | 1 << 6)) != 0               # bridge / tunnel ways: the terrain is not the road
    curv, grad, gindex = profile.build(dem, cum, xs, ys, wstart, wend, deck, gidx, way_of, pa, plen, e_p, e_b, pw,
                                       length_dm)
    elev = dict(requested=dem.requested, tiles=dem.tiles, downloaded_bytes=dem.downloaded) if dem else None
    feats = features(raw, refs, is_g, way_of, pa, pb, pw, cum, node_ref, e_p, e_b, rev_first, ro)
    return SimpleNamespace(features=feats, curv=curv, grad=grad, grad_index=gindex, elev=elev,
        n=n, m=m, node_xy=node_xy, node_ref=node_ref, node_flags=nf, fwd_first=fwd_first, rev_first=rev_first,
        e_src=e_src, e_tgt=e_tgt, weight=weight, length_dm=length_dm, attr=attr, label=label, flags=flags,
        geom_first=gfirst[e_p], geom_count=gcnt[e_p], road_class=wcls[e_w], speed=np.clip(np.rint(spd[o]), 1, 255),
        way_id=wid[e_w], rev_src=e_src[ro], rev_edge=ro, geom=geom, uniq_nodes=n_osm,
        stats=dict(ways=nway, way_node_refs=nref, nodes_before_scc=n_before, edges_before_scc=m_before,
                   scc_count=int(ncomp), barrier_copies=int(nbar.sum()), feature_records=len(feats), dem_s=round(t1 - t0, 1), profile_s=round(time.perf_counter() - t1, 1)))


FEAT_DT = np.dtype([("edge", "<u4"), ("detail", "<u4"), ("frac", "<u2"), ("type", "u1"), ("dir", "u1")])


def features(raw, refs, is_g, way_of, pa, pb, pw, cum, node_ref, e_p, e_b, rev_first, ro):
    """FEATURES records (graph.md 1.2): each tagged node on every directed edge it lies on. A shape point lies inside
    the edges of its piece; a graph node is placed at the end (frac 1) of its incoming edges. A tagged direction
    keeps only the edges travelling that way along the tagged node's way (dir 1); untagged is dir 0, 'all' dir 2."""
    out = []
    if raw.nfeat:
        q = np.flatnonzero(np.isin(refs, np.fromiter(raw.nfeat, np.int64, len(raw.nfeat))))
        pk = e_p * 2 + e_b                       # directed edge of (piece, backward?)
        po = np.argsort(pk)
        spk = pk[po]
        need = set(refs[q[is_g[q]]].tolist())
        nid = {r: i for i, r in enumerate(node_ref.tolist()) if r in need}
        done = set()

        def emit(e, frac, back):
            for typ, d, det in raw.nfeat[r]:
                if d in ("f", "b") and (d == "b") != bool(back):
                    continue
                out.append((e, det, round(frac * 65535), typ, 2 if d == "all" else 1 if d else 0))

        for qi in q.tolist():
            r = int(refs[qi])
            if is_g[qi]:
                v = nid.get(r)
                if v is not None and v not in done:
                    done.add(v)
                    for e in ro[rev_first[v]:rev_first[v + 1]].tolist():
                        emit(e, 1.0, e_b[e])
                continue
            p = int(np.searchsorted(pa, qi, "right")) - 1
            if p < 0 or pw[p] != way_of[qi] or qi >= pb[p]:
                continue
            f = (cum[qi] - cum[pa[p]]) / max(cum[pb[p]] - cum[pa[p]], 1e-9)
            for back in (0, 1):
                i = int(np.searchsorted(spk, p * 2 + back))
                if i < len(spk) and spk[i] == p * 2 + back:
                    emit(int(po[i]), 1 - f if back else f, back)
    a = np.array(out, FEAT_DT)
    return a[np.lexsort((a["frac"], a["edge"]))]
