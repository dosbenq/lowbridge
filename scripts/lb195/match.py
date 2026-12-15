"""Match TomTom flow pieces to graph edges by buffered geometry plus a direction check; report rates and a map."""
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np
from scipy.spatial import cKDTree

sys.path.insert(0, str(Path(__file__).parent))
from graph import CLASS, Graph  # noqa: E402
import tomtom  # noqa: E402

LAT0 = 35.9
KX, KY = 111320 * math.cos(math.radians(LAT0)), 110574
STEP = 8.0          # sampling step along both polylines, metres
RADIUS = 15.0       # buffer
MAX_TURN = 35.0     # direction tolerance, degrees
MIN_COVER = 0.7     # share of a piece's samples that must land on a graph edge


def xy(lat, lon):
    return (np.asarray(lon) + 78.9) * KX, (np.asarray(lat) - LAT0) * KY


def sample(xs, ys, step=STEP):
    """Points every `step` m along a polyline and the bearing (degrees, 0 = east, ccw) of their segment."""
    px, py, br = [], [], []
    for i in range(len(xs) - 1):
        dx, dy = xs[i + 1] - xs[i], ys[i + 1] - ys[i]
        d = math.hypot(dx, dy)
        if d < 0.5:
            continue
        k = max(1, int(round(d / step)))
        a = math.degrees(math.atan2(dy, dx))
        for j in range(k):
            t = (j + 0.5) / k
            px.append(xs[i] + dx * t)
            py.append(ys[i] + dy * t)
            br.append(a)
    return np.array(px), np.array(py), np.array(br)


def load_pieces(tiles):
    """Decode tiles -> deduplicated pieces (by OpenLR + direction, longest geometry kept)."""
    best = {}
    n_raw = 0
    for z, x, y in tiles:
        d = tomtom.decode_mvt((tomtom.TILES / f"{z}_{x}_{y}.mvt").read_bytes())
        layer = d.get("Traffic flow")
        if not layer:
            continue
        for f in layer["features"]:
            if f["type"] != 2:
                continue
            for part in tomtom.feature_lonlat(z, x, y, layer["extent"], f["geom"]):
                n_raw += 1
                lon = np.array([p[0] for p in part])
                lat = np.array([p[1] for p in part])
                X, Y = xy(lat, lon)
                length = float(np.hypot(np.diff(X), np.diff(Y)).sum())
                key = (f["props"].get("openlr"), round(X[0] / 5), round(Y[0] / 5))
                pr = dict(f["props"], x=X, y=Y, length=length, z=z)
                if key[0] is None:
                    key = (id(pr), 0, 0)
                if key not in best or best[key]["length"] < length:
                    best[key] = pr
    return list(best.values()), n_raw


def load_edges(g, box):
    ids = g.edges_in_box(*box)
    P, B, E = [], [], []
    for eid in ids:
        pl = g.polyline(int(eid))
        X, Y = xy([p[0] for p in pl], [p[1] for p in pl])
        px, py, br = sample(X, Y)
        P.append(np.c_[px, py])
        B.append(br)
        E.append(np.full(len(px), eid))
    return np.vstack(P), np.concatenate(B), np.concatenate(E)


def angdiff(a, b):
    return np.abs((a - b + 180) % 360 - 180)


def match(pieces, tree, ebr, eid, directed=True, radius=RADIUS):
    """-> per piece (covered share, {edge id: samples hit})."""
    out = []
    for p in pieces:
        px, py, br = sample(p["x"], p["y"])
        if len(px) == 0:
            out.append((0.0, {})); continue
        hits = tree.query_ball_point(np.c_[px, py], radius)
        votes, cov = defaultdict(int), 0
        for h, b in zip(hits, br):
            if not h:
                continue
            h = np.asarray(h)
            ok = h[angdiff(ebr[h], b) <= MAX_TURN] if directed else h[np.minimum(angdiff(ebr[h], b), angdiff(ebr[h], b + 180)) <= MAX_TURN]
            if len(ok):
                cov += 1
                for e in np.unique(eid[ok]):
                    votes[int(e)] += 1
        out.append((cov / len(px), dict(votes)))
    return out


def tomtom_class(p):
    return p.get("road_category", "?")


def main(zoom):
    plan = json.load(open("data/lb195/plan.json"))
    tiles = sorted({(zoom, x, y) for k, v in plan.items() if k.endswith(f"_z{zoom}") for x, y in v})
    g = Graph("data/m5/north-carolina.graph")
    pieces, n_raw = load_pieces(tiles)
    allx = np.concatenate([p["x"] for p in pieces]); ally = np.concatenate([p["y"] for p in pieces])
    pad = 0.003
    lon0, lat0 = allx.min() / KX - 78.9, ally.min() / KY + LAT0
    lon1, lat1 = allx.max() / KX - 78.9, ally.max() / KY + LAT0
    P, ebr, eid = load_edges(g, (lat0 - pad, lat1 + pad, lon0 - pad, lon1 + pad))
    tree = cKDTree(P)
    res = match(pieces, tree, ebr, eid, True)
    und = match(pieces, tree, ebr, eid, False)
    return g, pieces, res, und, tiles, n_raw, (P, ebr, eid)
