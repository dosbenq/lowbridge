"""Numpy reader for .graph files (docs/interfaces/graph.md), enough for LB-195: edge polylines and routing."""
import json
import struct
import numpy as np
import scipy.sparse as sp
from scipy.sparse.csgraph import dijkstra

NONE = 0xFFFFFFFF
SEC = {1: "NODES", 3: "FWD_FIRST_OUT", 4: "EDGES", 10: "GEOMETRY", 18: "METADATA"}
CLASS = {0: "motorway", 1: "trunk", 2: "primary", 3: "secondary", 4: "tertiary", 5: "unclassified",
         6: "residential", 7: "living_street", 8: "service", 9: "track", 255: "other"}
EDGE_DT = np.dtype([("target", "<u4"), ("weight", "<u4"), ("length_dm", "<u4"), ("geom_first", "<u4"),
                    ("attr", "<u4"), ("label", "<u4"), ("geom_count", "<u2"), ("flags", "<u2"),
                    ("rc", "u1"), ("speed", "u1"), ("res", "<u2")])


class Graph:
    def __init__(self, path):
        d = np.memmap(path, dtype="u1", mode="r")
        magic, _, _, cnt, self.n, self.m = struct.unpack_from("<4sHHIII", bytes(d[:20]))
        assert magic == b"LBGR"
        sec = {}
        for i in range(cnt):
            sid, rs, off, ln, _, _ = struct.unpack_from("<IIQQII", bytes(d[32 + 32 * i:64 + 32 * i]))
            if sid in SEC:
                sec[SEC[sid]] = (off, ln)

        def arr(name, dt):
            off, ln = sec[name]
            return np.frombuffer(d[off:off + ln], dtype=dt)
        nodes = arr("NODES", "<i4").reshape(-1, 2)
        self.nlat, self.nlon = nodes[:, 0] / 1e7, nodes[:, 1] / 1e7
        geo = arr("GEOMETRY", "<i4").reshape(-1, 2)
        self.glat, self.glon = geo[:, 0] / 1e7, geo[:, 1] / 1e7
        self.first = arr("FWD_FIRST_OUT", "<u4")
        self.e = arr("EDGES", EDGE_DT)
        self.src = np.repeat(np.arange(self.n, dtype=np.uint32), np.diff(self.first))
        self.meta = json.loads(bytes(arr("METADATA", "u1")))

    def polyline(self, eid):
        """[(lat, lon)] of edge `eid`: source node, shape points, target node."""
        e = self.e[eid]
        pts = [(self.nlat[self.src[eid]], self.nlon[self.src[eid]])]
        if e["geom_first"] != NONE and e["geom_count"]:
            g = range(e["geom_first"], e["geom_first"] + e["geom_count"])
            if e["flags"] & 1:
                g = reversed(g)
            pts += [(self.glat[i], self.glon[i]) for i in g]
        pts.append((self.nlat[e["target"]], self.nlon[e["target"]]))
        return pts

    def edges_in_box(self, lat0, lat1, lon0, lon1):
        t = self.e["target"]
        ok = (self.nlat[self.src] >= lat0) & (self.nlat[self.src] <= lat1) & (self.nlon[self.src] >= lon0) & (self.nlon[self.src] <= lon1)
        ok |= (self.nlat[t] >= lat0) & (self.nlat[t] <= lat1) & (self.nlon[t] >= lon0) & (self.nlon[t] <= lon1)
        return np.nonzero(ok)[0]

    def nearest_node(self, lat, lon, roads=None):
        d = (self.nlat - lat) ** 2 + ((self.nlon - lon) * np.cos(np.radians(lat))) ** 2
        return int(np.argmin(d))

    def router(self):
        """Min-weight simple graph (parallel edges collapsed) for scipy; returns (csr, edge-id of each csr entry)."""
        order = np.lexsort((self.e["weight"], self.e["target"], self.src))
        s, t = self.src[order], self.e["target"][order]
        keep = np.ones(len(order), bool)
        keep[1:] = (s[1:] != s[:-1]) | (t[1:] != t[:-1])
        order = order[keep]
        s, t = self.src[order], self.e["target"][order]
        w = self.e["weight"][order].astype(np.float64)
        ptr = np.concatenate([[0], np.cumsum(np.bincount(s, minlength=self.n))])
        return sp.csr_matrix((w, t, ptr), shape=(self.n, self.n)), order

    def route(self, csr, order, a, b):
        """Shortest path a -> b as a list of edge ids (turn restrictions ignored; tile counting only)."""
        _, pred = dijkstra(csr, indices=a, return_predecessors=True)
        path, v = [], b
        if pred[v] < 0 and v != a:
            return None
        while v != a:
            u = pred[v]
            lo, hi = csr.indptr[u], csr.indptr[u + 1]
            k = lo + int(np.nonzero(csr.indices[lo:hi] == v)[0][0])
            path.append(int(order[k]))
            v = u
        return path[::-1]
