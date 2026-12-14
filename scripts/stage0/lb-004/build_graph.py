"""LB-004 step 2: OSM .pbf -> directed car road graph for the Porto-metro bbox,
with speed-limit-only edge travel times.

Usage: uv run --with scipy python -I build_graph.py <region.osm.pbf> <out.npz> <out_stats.json>

Speed per way: parsed OSM `maxspeed` if present, else DEFAULT_KMH[highway].
Edge time = length / speed. Keeps the largest strongly connected component.
"""
import json
import re
import sys

import numpy as np
import osmium
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components

BBOX = (-8.75, 41.05, -8.45, 41.30)  # same as prep_trips.py
R = 6371008.8

# Defaults (km/h) when maxspeed is missing. Portugal legal limits: 50 in
# built-up areas, 90 rural roads, 100 expressways, 120 motorways. The bbox is
# mostly built-up, so ordinary classes take the urban 50.
DEFAULT_KMH = {
    "motorway": 120, "motorway_link": 60,
    "trunk": 100, "trunk_link": 50,
    "primary": 50, "primary_link": 50,
    "secondary": 50, "secondary_link": 50,
    "tertiary": 50, "tertiary_link": 50,
    "unclassified": 50, "residential": 50, "road": 50,
    "living_street": 20, "service": 20,
}
ZONE_KMH = {"pt:urban": 50, "pt:rural": 90, "pt:trunk": 100, "pt:motorway": 120,
            "pt:living_street": 20, "walk": 7}
NO_ACCESS = {"no", "private"}


def parse_maxspeed(v):
    if v is None:
        return None
    v = v.strip().lower()
    if v in ZONE_KMH:
        return float(ZONE_KMH[v])
    m = re.match(r"^(\d+(?:\.\d+)?)\s*(mph|km/h|kmh|kph)?$", v)
    if not m:
        return None
    s = float(m.group(1))
    if m.group(2) == "mph":
        s *= 1.609344
    return s if 5 <= s <= 150 else None


class H(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.node_id = {}
        self.lon, self.lat = [], []
        self.u, self.v, self.len_m, self.kmh, self.explicit, self.hw = [], [], [], [], [], []
        self.n_ways = 0
        self.unparsed = {}

    def nid(self, ref, loc):
        i = self.node_id.get(ref)
        if i is None:
            i = len(self.lon)
            self.node_id[ref] = i
            self.lon.append(loc.lon)
            self.lat.append(loc.lat)
        return i

    def way(self, w):
        t = w.tags
        hw = t.get("highway")
        if hw not in DEFAULT_KMH or t.get("area") == "yes":
            return
        if t.get("access") in NO_ACCESS or t.get("motor_vehicle") in NO_ACCESS \
                or t.get("motorcar") in NO_ACCESS:
            return
        if hw == "service" and t.get("service") in ("parking_aisle", "drive-through"):
            pass  # kept: trips often start in parking areas
        try:
            locs = [(n.ref, n.location) for n in w.nodes]
        except osmium.InvalidLocationError:
            return
        if not any(BBOX[0] <= l.lon <= BBOX[2] and BBOX[1] <= l.lat <= BBOX[3] for _, l in locs if l.valid()):
            return
        if not all(l.valid() for _, l in locs):
            return
        ms_raw = t.get("maxspeed")
        ms = parse_maxspeed(ms_raw)
        if ms_raw is not None and ms is None:
            self.unparsed[ms_raw] = self.unparsed.get(ms_raw, 0) + 1
        explicit = ms is not None
        kmh = ms if explicit else float(DEFAULT_KMH[hw])
        ow = t.get("oneway", "")
        fwd, bwd = True, True
        if ow in ("yes", "true", "1"):
            bwd = False
        elif ow == "-1":
            fwd = False
        elif ow != "no" and (t.get("junction") in ("roundabout", "circular") or hw == "motorway"):
            bwd = False
        ids = [self.nid(r, l) for r, l in locs]
        self.n_ways += 1
        for (a, la), (b, lb), ia, ib in zip(locs[:-1], locs[1:], ids[:-1], ids[1:]):
            d = hav(la.lon, la.lat, lb.lon, lb.lat)
            if fwd:
                self._add(ia, ib, d, kmh, explicit, hw)
            if bwd:
                self._add(ib, ia, d, kmh, explicit, hw)

    def _add(self, a, b, d, kmh, explicit, hw):
        self.u.append(a); self.v.append(b); self.len_m.append(d)
        self.kmh.append(kmh); self.explicit.append(explicit); self.hw.append(hw)


def hav(lon1, lat1, lon2, lat2):
    lon1, lat1, lon2, lat2 = map(np.radians, (lon1, lat1, lon2, lat2))
    a = np.sin((lat2 - lat1) / 2) ** 2 + np.cos(lat1) * np.cos(lat2) * np.sin((lon2 - lon1) / 2) ** 2
    return float(2 * R * np.arcsin(np.sqrt(a)))


def main(pbf, out, stats_out):
    h = H()
    h.apply_file(pbf, locations=True, idx="flex_mem")
    u = np.array(h.u); v = np.array(h.v)
    L = np.array(h.len_m); S = np.array(h.kmh); E = np.array(h.explicit)
    HW = np.array(h.hw)
    keep = u != v
    u, v, L, S, E, HW = u[keep], v[keep], L[keep], S[keep], E[keep], HW[keep]
    n = len(h.lon)
    T = L / (S / 3.6)
    # Largest strongly connected component.
    A = csr_matrix((np.ones(len(u)), (u, v)), shape=(n, n))
    _, lab = connected_components(A, directed=True, connection="strong")
    big = np.argmax(np.bincount(lab))
    in_scc = lab == big
    m = in_scc[u] & in_scc[v]
    remap = -np.ones(n, dtype=np.int64)
    remap[in_scc] = np.arange(in_scc.sum())
    u2, v2 = remap[u[m]], remap[v[m]]
    lon = np.array(h.lon)[in_scc]; lat = np.array(h.lat)[in_scc]
    # Parallel edges: keep the fastest (csr would otherwise sum duplicates).
    order = np.lexsort((T[m], v2, u2))
    uu, vv, tt, ll, ss, ee, hh = u2[order], v2[order], T[m][order], L[m][order], S[m][order], E[m][order], HW[m][order]
    first = np.ones(len(uu), dtype=bool)
    first[1:] = (uu[1:] != uu[:-1]) | (vv[1:] != vv[:-1])
    np.savez_compressed(out, u=uu[first], v=vv[first], time_s=tt[first], len_m=ll[first],
                        kmh=ss[first], explicit=ee[first], lon=lon, lat=lat)
    ll_k, ee_k, hh_k, ss_k = ll[first], ee[first], hh[first], ss[first]
    by_class = {}
    for c in sorted(set(hh_k)):
        mc = hh_k == c
        by_class[c] = {"km": round(float(ll_k[mc].sum()) / 1000, 1),
                       "explicit_maxspeed_share_by_length": round(float(ll_k[mc & ee_k].sum() / ll_k[mc].sum()), 3),
                       "mean_kmh_length_weighted": round(float((ss_k[mc] * ll_k[mc]).sum() / ll_k[mc].sum()), 1)}
    stats = {
        "bbox": BBOX, "ways_used": h.n_ways, "nodes_total": n, "nodes_scc": int(in_scc.sum()),
        "directed_edges_scc": int(first.sum()),
        "directed_km_scc": round(float(ll_k.sum()) / 1000, 1),
        "explicit_maxspeed_share_by_length": round(float(ll_k[ee_k].sum() / ll_k.sum()), 3),
        "by_class": by_class,
        "default_kmh": DEFAULT_KMH,
        "unparsed_maxspeed_values_top": sorted(h.unparsed.items(), key=lambda kv: -kv[1])[:15],
    }
    with open(stats_out, "w") as f:
        json.dump(stats, f, indent=2)
    print(json.dumps(stats, indent=2))


if __name__ == "__main__":
    main(*sys.argv[1:4])
