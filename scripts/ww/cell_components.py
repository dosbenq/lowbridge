#!/usr/bin/env python3
"""Which tiles of a cell set hold roads that are not connected to the largest road network (Alaska, the Hawaiian islands, ...).

  uv run --with scipy python scripts/ww/cell_components.py data/ww20/cells out.json

Reads every local cell, joins them on node keys and takes the weak components of the result (about 6 minutes and 5 GB for the US).
The output is what `CellConnectivity` reads in the app: two points whose tiles share no component have no road between them, which the
router can say before it downloads anything. Weak components are a lower bound on separation: sharing one promises nothing.
"""
import json
import lzma
import sys
from pathlib import Path

import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cells_v1 as C  # noqa: E402

root = Path(sys.argv[1])
idx = json.loads((root / "cells.json").read_text())
rows = sorted((r for r in idx["cells"] if r["level"] == "local"), key=lambda r: (r["x"], r["y"]))
keys, src, tgt, spans = [], [], [], []
for n, r in enumerate(rows):
    meta, a = C.unpack(lzma.decompress((root / (r["key"] + ".cell.xz")).read_bytes()))[:2]
    osm = a["n_osm"].astype(np.uint64)
    first = a["first_out"].astype(np.int64)
    t = a["e_tgt"].astype(np.int64)
    s = np.repeat(np.arange(len(osm)), np.diff(first))
    to = np.zeros(len(t), np.uint64)
    border = t == 0xFFFFFFFF
    to[~border] = osm[t[~border]]
    to[a["b_edge"].astype(np.int64)] = a["b_osm"].astype(np.uint64)
    keys.append(osm); src.append(osm[s]); tgt.append(to)
    spans.append(len(osm))
    if n % 500 == 0:
        print(n, len(rows), flush=True)
allk = np.concatenate(keys); del keys
uniq = np.unique(allk)
node = np.searchsorted(uniq, allk).astype(np.int32); del allk
def ix(parts, uniq):
    out = []
    while parts:
        p = parts.pop(0)
        out.append(np.searchsorted(uniq, p).astype(np.int32))
    return np.concatenate(out)
s = ix(src, uniq); t = ix(tgt, uniq)
N = len(uniq); del uniq
print("nodes", N, "edges", len(s), flush=True)
g = coo_matrix((np.ones(len(s), np.int8), (s, t)), shape=(N, N)); del s, t
k, lab = connected_components(g, directed=True, connection="weak"); del g
sizes = np.bincount(lab)
order = np.argsort(-sizes)
rank = np.empty(k, np.int32); rank[order] = np.arange(k)
lab = rank[lab]; sizes = sizes[order]
print("components", k, "largest", sizes[:30].tolist(), flush=True)
tiles = {}
off = 0
for r, m in zip(rows, spans):
    c = sorted(set(lab[node[off:off + m]].tolist()))
    off += m
    if c != [0]:
        tiles[f"{r['x']}/{r['y']}"] = c
g = idx["graph"]
out = {"graph": {"nodes": g.get("nodes"), "edges": g.get("edges")}, "zoom": idx["levels"]["local"]["zoom"], "components": int(k),
       "sizes": sizes.tolist(), "tiles": dict(sorted(tiles.items()))}
Path(sys.argv[2]).write_text(json.dumps(out, separators=(",", ":")) + "\n")
print("tiles not purely in the largest component:", len(tiles), "of", len(rows))
