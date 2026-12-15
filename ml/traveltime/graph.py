"""Rebuild LB-004's Porto car graph with extra per-edge attributes.

Same ways, speeds, SCC and parallel-edge rule as scripts/stage0/lb-004/build_graph.py
(its handler is reused), plus: highway class, lanes per direction, and whether
the edge ends at a traffic-signal node. run.py asserts u/v/time_s match LB-004.
"""
import numpy as np
import osmium
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components

from . import stage0

bg = stage0("build_graph")
CLASSES = list(bg.DEFAULT_KMH)  # highway values, index = class code


def _lanes(t):
    try:
        n = float(t.get("lanes", "").split(";")[0])
    except ValueError:
        return np.nan
    return n if 0 < n <= 10 else np.nan


class H(bg.H):
    def __init__(self):
        super().__init__()
        self.lanes, self.signal_osm = [], set()

    def node(self, n):  # only tagged nodes reach here (EmptyTagFilter)
        if n.tags.get("highway") == "traffic_signals" or n.tags.get("crossing") == "traffic_signals":
            self.signal_osm.add(n.id)

    def way(self, w):
        t = w.tags
        ow = t.get("oneway", "")
        oneway = ow in ("yes", "true", "1", "-1") or (ow != "no" and (
            t.get("junction") in ("roundabout", "circular") or t.get("highway") == "motorway"))
        n = _lanes(t)
        self._cur_lanes = n if oneway or np.isnan(n) else max(1.0, n / 2)
        super().way(w)

    def _add(self, a, b, d, kmh, explicit, hw):
        super()._add(a, b, d, kmh, explicit, hw)
        self.lanes.append(self._cur_lanes)


def build(pbf, out):
    h = H()
    h.apply_file(pbf, locations=True, idx="flex_mem", filters=[osmium.filter.EmptyTagFilter()])
    u, v = np.array(h.u), np.array(h.v)
    L, S, E = np.array(h.len_m), np.array(h.kmh), np.array(h.explicit)
    C = np.array([CLASSES.index(x) for x in h.hw], dtype=np.int8)
    LN = np.array(h.lanes)
    keep = u != v
    u, v, L, S, E, C, LN = (x[keep] for x in (u, v, L, S, E, C, LN))
    n = len(h.lon)
    T = L / (S / 3.6)
    sig = np.zeros(n, bool)
    sig[[i for r, i in h.node_id.items() if r in h.signal_osm]] = True
    _, lab = connected_components(csr_matrix((np.ones(len(u)), (u, v)), shape=(n, n)),
                                  directed=True, connection="strong")
    in_scc = lab == np.argmax(np.bincount(lab))
    m = in_scc[u] & in_scc[v]
    remap = -np.ones(n, dtype=np.int64)
    remap[in_scc] = np.arange(in_scc.sum())
    u2, v2 = remap[u[m]], remap[v[m]]
    order = np.lexsort((T[m], v2, u2))
    cols = [x[m][order] for x in (T, L, S, E, C, LN)]
    uu, vv = u2[order], v2[order]
    first = np.ones(len(uu), dtype=bool)
    first[1:] = (uu[1:] != uu[:-1]) | (vv[1:] != vv[:-1])
    tt, ll, ss, ee, cc, ln = (x[first] for x in cols)
    np.savez_compressed(out, u=uu[first], v=vv[first], time_s=tt, len_m=ll, kmh=ss, explicit=ee,
                        hw=cc, lanes=ln, lon=np.array(h.lon)[in_scc], lat=np.array(h.lat)[in_scc],
                        signal=sig[in_scc])
