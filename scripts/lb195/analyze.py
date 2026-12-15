"""LB-195 analysis: match rates by road class at z12/z13/z14, edge coverage, speed units, and the map PNG."""
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import match as M  # noqa: E402
import tomtom  # noqa: E402
from graph import CLASS  # noqa: E402

OUT = Path("data/lb195")


def tile_box_xy(z, x, y):
    lon0, lat0 = tomtom.tile_origin_lonlat(z, x, y)
    lon1, lat1 = tomtom.tile_origin_lonlat(z, x + 1, y + 1)
    X0, Y0 = M.xy(lat0, lon0)
    X1, Y1 = M.xy(lat1, lon1)
    return min(X0, X1), max(X0, X1), min(Y0, Y1), max(Y0, Y1)


def run(zoom, ref_tiles=None):
    g, pieces, res, und, tiles, n_raw, (P, ebr, eid) = M.main(zoom)
    footprint = [tile_box_xy(*t) for t in (ref_tiles or tiles)]
    per_class = defaultdict(lambda: dict(n=0, matched=0, len=0.0, len_matched=0.0))
    votes_per_edge = defaultdict(int)
    for p, (cv, votes) in zip(pieces, res):
        c = per_class[p.get("road_category", "?")]
        c["n"] += 1
        c["len"] += p["length"]
        if cv >= M.MIN_COVER:
            c["matched"] += 1
            c["len_matched"] += p["length"]
            for e, v in votes.items():
                votes_per_edge[e] += v
    # our edges whose midpoint is inside the footprint
    ids, first = np.unique(eid, return_index=True)
    counts = np.diff(np.append(first, len(eid)))
    mid = P[first + counts // 2]
    inside = np.zeros(len(ids), bool)
    for x0, x1, y0, y1 in footprint:
        inside |= (mid[:, 0] >= x0) & (mid[:, 0] < x1) & (mid[:, 1] >= y0) & (mid[:, 1] < y1)
    cov = defaultdict(lambda: dict(n=0, covered=0, len=0.0, len_covered=0.0))
    for e, k, n in zip(ids[inside], np.nonzero(inside)[0], counts[inside]):
        c = cov[CLASS[int(g.e["rc"][e])]]
        ln = float(g.e["length_dm"][e]) / 10
        c["n"] += 1
        c["len"] += ln
        if votes_per_edge.get(int(e), 0) >= min(2, n):
            c["covered"] += 1
            c["len_covered"] += ln
    # speed units: pieces at free flow vs the matched edge's speed
    ratios_kmh = []
    agree = defaultdict(lambda: defaultdict(int))
    perp, nedges = [], []
    for p, (cv, votes) in zip(pieces, res):
        if cv < M.MIN_COVER or not votes:
            continue
        top = max(votes, key=votes.get)
        agree[p.get("road_category")][CLASS[int(g.e["rc"][top])]] += 1
        nedges.append(len([e for e, v in votes.items() if v >= 2]))
        if p.get("relative_speed", 0) >= 0.98 and p.get("absolute_speed"):
            ratios_kmh.append(p["absolute_speed"] / float(g.e["speed"][top]))
    # direction check: reverse every piece; rate of pieces still matched shows how much the check bites
    flipped = [dict(p, x=p["x"][::-1], y=p["y"][::-1]) for p in pieces]
    P_tree = M.cKDTree(P)
    res_rev = M.match(flipped, P_tree, ebr, eid, True)
    rev_rate = float(np.mean([cv >= M.MIN_COVER for cv, _ in res_rev]))
    rep = dict(zoom=zoom, tiles=len(tiles), raw_parts=n_raw, pieces=len(pieces),
               piece_bytes=sum((tomtom.TILES / f"{z}_{x}_{y}.mvt").stat().st_size for z, x, y in tiles),
               match={k: v for k, v in per_class.items()}, edge_cover={k: v for k, v in cov.items()},
               directed_rate=float(np.mean([cv >= M.MIN_COVER for cv, _ in res])),
               undirected_rate=float(np.mean([cv >= M.MIN_COVER for cv, _ in und])),
               reversed_pieces_rate=rev_rate,
               speed_ratio_abs_over_edge_kmh=dict(n=len(ratios_kmh), median=float(np.median(ratios_kmh)) if ratios_kmh else None,
                                                  p10=float(np.percentile(ratios_kmh, 10)) if ratios_kmh else None,
                                                  p90=float(np.percentile(ratios_kmh, 90)) if ratios_kmh else None),
               edges_per_piece=dict(median=float(np.median(nedges)), p90=float(np.percentile(nedges, 90)), max=int(max(nedges))),
               class_agreement={k: dict(v) for k, v in agree.items()},
               relative_speed_lt_0_8=float(np.mean([p.get("relative_speed", 1) < 0.8 for p in pieces])),
               has_openlr=float(np.mean(["openlr" in p for p in pieces])))
    return rep, (g, pieces, res, P, eid, ebr, ids, inside, votes_per_edge, tiles)


def main():
    reps = {}
    ref = None
    for z in (14, 13, 12):
        rep, ctx = run(z, ref)
        if z == 14:
            ref = ctx[-1]
            keep = ctx
        reps[z] = rep
        print(json.dumps({k: v for k, v in rep.items() if k not in ("match", "edge_cover", "class_agreement")}), flush=True)
    json.dump(reps, open(OUT / "analysis.json", "w"), indent=1)
    import pickle
    pickle.dump({k: v for k, v in keep[1:3]}, open(OUT / "keep.pkl", "wb")) if False else None
    return keep


if __name__ == "__main__":
    main()
