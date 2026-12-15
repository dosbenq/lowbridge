"""Piece match rate versus buffer radius at z12 and z14 (cached tiles only, no API calls)."""
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import match as M  # noqa: E402

plan = json.load(open("data/lb195/plan.json"))
g = M.Graph("data/m5/north-carolina.graph")
for z in (14, 12):
    tiles = sorted({(z, x, y) for k, v in plan.items() if k.endswith(f"_z{z}") for x, y in v})
    pieces, _ = M.load_pieces(tiles)
    ax = np.concatenate([p["x"] for p in pieces]); ay = np.concatenate([p["y"] for p in pieces])
    P, ebr, eid = M.load_edges(g, (ay.min() / M.KY + M.LAT0 - .003, ay.max() / M.KY + M.LAT0 + .003,
                                   ax.min() / M.KX - 78.9 - .003, ax.max() / M.KX - 78.9 + .003))
    tree = M.cKDTree(P)
    for r in (4, 8, 15):
        res = M.match(pieces, tree, ebr, eid, True, radius=r)
        print(f"z{z} radius {r} m: pieces {len(pieces)} matched {np.mean([c >= M.MIN_COVER for c, _ in res]):.4f}", flush=True)
