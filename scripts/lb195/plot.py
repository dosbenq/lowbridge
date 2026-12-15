"""Small map of matched / unmatched TomTom pieces and uncovered graph edges -> results/rq/LB-195-map.png."""
import json
import sys
from pathlib import Path

import matplotlib
import numpy as np

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

sys.path.insert(0, str(Path(__file__).parent))
import analyze as A  # noqa: E402
import match as M  # noqa: E402

plan = json.load(open("data/lb195/plan.json"))
rep, ctx = A.run(14)
g, pieces, res, P, eid, ebr, ids, inside, votes, tiles = ctx
fig, axes = plt.subplots(1, 2, figsize=(11, 5.2), dpi=90)
for ax, key, title in ((axes[0], "city_z14", "Durham city corridor (Guess Rd to Fayetteville St)"),
                       (axes[1], "i40_z14", "I-40 Durham to Raleigh")):
    boxes = [A.tile_box_xy(14, x, y) for x, y in plan[key]]
    x0, x1 = min(b[0] for b in boxes), max(b[1] for b in boxes)
    y0, y1 = min(b[2] for b in boxes), max(b[3] for b in boxes)
    in_foot = np.zeros(len(P), bool)
    for b in boxes:
        in_foot |= (P[:, 0] >= b[0]) & (P[:, 0] < b[1]) & (P[:, 1] >= b[2]) & (P[:, 1] < b[3])
    covered = np.array([votes.get(int(e), 0) >= 2 for e in eid])
    m = in_foot & ~covered
    ax.scatter(P[m, 0], P[m, 1], s=0.15, c="#bdbdbd", linewidths=0, label="graph edge, no TomTom piece")
    for p, (cv, _) in zip(pieces, res):
        if p["x"].min() > x1 or p["x"].max() < x0 or p["y"].min() > y1 or p["y"].max() < y0:
            continue
        ok = cv >= M.MIN_COVER
        ax.plot(p["x"], p["y"], color="#1b7f3b" if ok else "#d62728", lw=0.6 if ok else 1.4, alpha=0.8 if ok else 1)
    ax.set_xlim(x0, x1); ax.set_ylim(y0, y1); ax.set_aspect("equal"); ax.set_xticks([]); ax.set_yticks([])
    ax.set_title(title, fontsize=9)
axes[0].plot([], [], color="#1b7f3b", label="TomTom piece, matched"); axes[0].plot([], [], color="#d62728", label="TomTom piece, unmatched")
axes[0].legend(fontsize=7, loc="lower left", markerscale=12)
fig.tight_layout()
fig.savefig("results/rq/LB-195-map.png")
