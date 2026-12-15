"""LB-004 split + speed-limit routing + per-trip route features.

Each trip is mapped to road edges by its shortest speed-limit route between the
snapped first and last GPS points (exactly LB-004's prediction path). Only O, D
and start time are used, so train and test features are built the same way and
no test duration information leaks in.
"""
import os
from multiprocessing import Pool

import numpy as np
import pandas as pd
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import dijkstra
from scipy.spatial import cKDTree

from . import stage0
from .graph import CLASSES

ev = stage0("evaluate_baseline")
GROUPS = ["motorway", "trunk", "primary", "secondary", "tertiary", "local", "minor"]
_G = {"unclassified": "local", "residential": "local", "road": "local",
      "living_street": "minor", "service": "minor"}
GROUP_OF = np.array([GROUPS.index(_G.get(c, c.removesuffix("_link"))) for c in CLASSES])


def lb004_split(trips_path, n=6000, seed=0, n_extra=0, extra_seed=1):
    """Same filters/split/sampling as LB-004; optionally a larger extra train sample."""
    df = pd.read_parquet(trips_path)
    valid, counts = ev.filter_trips(df)
    v = df[valid]
    train_pool, test_pool = v[v.ts < ev.SPLIT_TS], v[v.ts >= ev.SPLIT_TS]
    rng = np.random.default_rng(seed)  # train drawn first, then test: as in LB-004
    train = train_pool.iloc[np.sort(rng.choice(len(train_pool), n, replace=False))]
    test = test_pool.iloc[np.sort(rng.choice(len(test_pool), n, replace=False))]
    extra = train_pool.iloc[np.sort(np.random.default_rng(extra_seed).choice(
        len(train_pool), n_extra, replace=False))] if n_extra else None
    return train, test, extra, counts, (len(train_pool), len(test_pool))


class Graph:
    def __init__(self, path):
        g = np.load(path)
        self.g = {k: g[k] for k in g}
        self.n = n = len(self.g["lon"])
        u, v = self.g["u"], self.g["v"]
        self.key = u * n + v  # sorted (u, v) by construction
        und = np.unique(np.sort(np.c_[u, v], axis=1), axis=0)
        self.junction = np.bincount(und.ravel(), minlength=n) >= 3
        self.G = csr_matrix((self.g["time_s"], (u, v)), shape=(n, n))
        self.tree = cKDTree(ev.xy(self.g["lon"], self.g["lat"]))

    def edges(self, path):
        return np.searchsorted(self.key, path[:-1] * self.n + path[1:])


_W = None


def _init(path, times):
    global _W
    _W = Graph(path)
    _W.Gs = [_W.G] if times is None else [csr_matrix((t, (_W.g["u"], _W.g["v"])), shape=(_W.n, _W.n))
                                          for t in times]


def _route_chunk(args):
    """Returns per trip: (row, time_s, edge index array or None, junctions, signals)."""
    srcs, src, dst, rows, b = args
    out = []
    for i in range(0, len(srcs), 32):
        batch = srcs[i:i + 32]
        dist, pred = dijkstra(_W.Gs[b], directed=True, indices=batch, return_predecessors=True)
        for r, s in enumerate(batch):
            for j in np.nonzero(src == s)[0]:
                d = dst[j]
                path = [d]
                while path[-1] != s and path[-1] >= 0:
                    path.append(pred[r, path[-1]])
                if path[-1] != s:
                    out.append((rows[j], np.nan, None, 0, 0))
                    continue
                p = np.array(path[::-1])
                inner = p[1:-1]
                out.append((rows[j], dist[r, d], _W.edges(p), int(_W.junction[inner].sum()),
                            int(_W.g["signal"][p[1:]].sum())))
    return out


def route_all(graph_path, oi, di, bands=None, times=None, procs=None):
    """Parallel shortest-time routing for snapped node pairs (oi[k] -> di[k]).
    Optional: trip k uses edge times times[bands[k]] instead of the speed-limit times."""
    bands = np.zeros(len(oi), int) if bands is None else bands
    procs = procs or os.cpu_count()
    jobs = []
    for b in np.unique(bands):
        for c in np.array_split(np.unique(oi[bands == b]), procs * 8):
            m = np.isin(oi, c) & (bands == b)
            jobs.append((c, oi[m], di[m], np.nonzero(m)[0], b))
    with Pool(procs, initializer=_init, initargs=(graph_path, times)) as pool:
        res = [r for part in pool.map(_route_chunk, jobs) for r in part]
    return sorted(res, key=lambda r: r[0])


def features(d, graph, routed):
    """Per-trip features from the routed edges + start time (Europe/Lisbon)."""
    g = graph.g
    rows = []
    for _, t, e, nj, ns in routed:
        if e is None:
            rows.append({"pred_s": np.nan})
            continue
        L, T, ln = g["len_m"][e], g["time_s"][e], g["lanes"][e]
        grp = GROUP_OF[g["hw"][e]]
        r = {"pred_s": float(t), "route_m": float(L.sum()), "n_edges": len(e),
             "n_junctions": nj, "n_signals": ns, "explicit_share": float(L[g["explicit"][e]].sum() / L.sum())}
        known = np.isfinite(ln)
        r["lanes_known_share"] = float(L[known].sum() / L.sum())
        r["lanes_mean"] = float((ln[known] * L[known]).sum() / L[known].sum()) if known.any() else np.nan
        for k, name in enumerate(GROUPS):
            r[f"t_{name}"] = float(T[grp == k].sum())
        rows.append(r)
    f = pd.DataFrame(rows, index=d.index)
    local = pd.to_datetime(d.ts, unit="s", utc=True).dt.tz_convert("Europe/Lisbon")
    f["hour"] = local.dt.hour + local.dt.minute / 60
    f["dow"] = local.dt.dayofweek
    f["od_m"] = d.od_m
    f["duration_s"] = d.duration_s.astype(float)
    return f


def build(d, graph, graph_path):
    so, oi = graph.tree.query(ev.xy(d.o_lon, d.o_lat))
    sd, di = graph.tree.query(ev.xy(d.d_lon, d.d_lat))
    f = features(d, graph, route_all(graph_path, oi, di))
    f["snap_o_m"], f["snap_d_m"] = so, sd
    return f
