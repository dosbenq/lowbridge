"""LB-004 step 3: speed-limit-only ETA baseline on held-out Porto taxi trips.

Usage:
  uv run --with scipy python -I evaluate_baseline.py <trips.parquet> <graph.npz> <out_metrics.json> [n_per_split] [seed]

Split (temporal): train = trips starting before 2014-06-01 00:00 UTC,
test = trips starting on/after it (dataset ends 2014-06-30). A fixed-seed
random sample of n_per_split (default 6000) valid trips is drawn from each.

Prediction: snap first/last GPS point to the nearest graph node, run Dijkstra
on speed-limit edge times, predicted ETA = shortest time. Actual = (points-1)*15 s.
Calibrated variant: ETA * k, with k fitted on train to minimise absolute error
(weighted median of actual/pred, weights = pred).
Coarse-endpoint experiment: the same trips with O and D moved to the centre of
a 1 km grid cell (roughly census-tract scale in a dense city), re-routed, and
k re-fitted on coarsened train trips.
"""
import json
import os
import sys
import time

import numpy as np
import pandas as pd
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import dijkstra
from scipy.spatial import cKDTree

SPLIT_TS = int(pd.Timestamp("2014-06-01", tz="UTC").timestamp())
LAT0 = np.radians(41.16)
M_PER_DEG = 111_195.0
MAX_SNAP_M = 200.0
DIRECT_RATIO = 2.5  # trace length / straight-line O-D at most this -> "direct" trip
ROUTE_SECONDS = {}
BUCKETS = [(0, 2000), (2000, 5000), (5000, 10000), (10000, 1e9)]


def xy(lon, lat):
    return np.column_stack([np.asarray(lon) * M_PER_DEG * np.cos(LAT0), np.asarray(lat) * M_PER_DEG])


def filter_trips(df):
    steps = [("all", np.ones(len(df), bool))]
    m = ~df.missing_data.values; steps.append(("not MISSING_DATA", m.copy()))
    m &= df.n_pts.values >= 2; steps.append((">= 2 GPS points", m.copy()))
    m &= (df.duration_s.values >= 120) & (df.duration_s.values <= 3 * 3600)
    steps.append(("duration 120 s .. 3 h", m.copy()))
    m &= df.max_step_kmh.values <= 160; steps.append(("no GPS jump > 160 km/h", m.copy()))
    m &= df.all_in_bbox.values == 1.0; steps.append(("all points in Porto bbox", m.copy()))
    m &= df.od_m.values >= 500; steps.append(("straight-line O-D >= 500 m", m.copy()))
    return m, {k: int(v.sum()) for k, v in steps}


def route(G_time, G_len, src, dst):
    """Shortest-time route for each (src, dst). Returns time_s, len_m."""
    t_out = np.full(len(src), np.nan); l_out = np.full(len(src), np.nan)
    uniq = np.unique(src)
    B = 32
    for i in range(0, len(uniq), B):
        batch = uniq[i:i + B]
        dist, pred = dijkstra(G_time, directed=True, indices=batch, return_predecessors=True)
        for r, s in enumerate(batch):
            for j in np.nonzero(src == s)[0]:
                d = dst[j]
                t_out[j] = dist[r, d]
                # Walk predecessors to sum lengths.
                path = [d]
                while path[-1] != s and path[-1] >= 0:
                    path.append(pred[r, path[-1]])
                if path[-1] != s:
                    continue
                p = np.array(path[::-1])
                l_out[j] = float(np.asarray(G_len[p[:-1], p[1:]]).sum()) if len(p) > 1 else 0.0
    return t_out, l_out


def metrics(actual, pred):
    err = pred - actual
    ape = np.abs(err) / actual
    return {"n": int(len(actual)), "mae_s": round(float(np.mean(np.abs(err))), 1),
            "mape_pct": round(float(np.mean(ape) * 100), 1),
            "median_ape_pct": round(float(np.median(ape) * 100), 1),
            "bias_s_pred_minus_actual": round(float(np.mean(err)), 1),
            "median_actual_s": round(float(np.median(actual)), 1),
            "median_pred_s": round(float(np.median(pred)), 1)}


def fit_k(actual, pred):
    """argmin_k sum |actual - k*pred| = weighted median of actual/pred, weights pred."""
    r = actual / pred
    o = np.argsort(r)
    cw = np.cumsum(pred[o])
    return float(r[o][np.searchsorted(cw, cw[-1] / 2)])


def run_split(name, d, G_time, G_len, tree, node_xy, coarse=False):
    oxy = xy(d.o_lon, d.o_lat); dxy = xy(d.d_lon, d.d_lat)
    if coarse:
        oxy = (np.floor(oxy / 1000) + 0.5) * 1000
        dxy = (np.floor(dxy / 1000) + 0.5) * 1000
    so, oi = tree.query(oxy); sd, di = tree.query(dxy)
    t0 = time.time()
    t, l = route(G_time, G_len, oi, di)
    out = d.copy()
    out["snap_o_m"], out["snap_d_m"], out["pred_s"], out["route_m"] = so, sd, t, l
    secs = time.time() - t0
    ROUTE_SECONDS[name] = round(secs, 1)
    print(f"{name}: routed {len(d)} trips in {secs:.1f} s", flush=True)
    return out


def block(df, k):
    a = df.duration_s.values.astype(float); p = df.pred_s.values
    res = {"speed_limit_only": metrics(a, p), "global_factor": metrics(a, k * p)}
    res["by_route_length"] = {}
    for lo, hi in BUCKETS:
        m = (df.route_m.values >= lo) & (df.route_m.values < hi)
        if m.sum() >= 30:
            res["by_route_length"][f"{lo / 1000:g}-{hi / 1000:g} km" if hi < 1e9 else f">={lo / 1000:g} km"] = {
                "speed_limit_only": metrics(a[m], p[m]), "global_factor": metrics(a[m], k * p[m])}
    return res


def main(trips_path, graph_path, out_path, n_per_split=6000, seed=0):
    n_per_split, seed = int(n_per_split), int(seed)
    df = pd.read_parquet(trips_path)
    valid, counts = filter_trips(df)
    v = df[valid]
    train_pool = v[v.ts < SPLIT_TS]; test_pool = v[v.ts >= SPLIT_TS]
    rng = np.random.default_rng(seed)
    train = train_pool.iloc[np.sort(rng.choice(len(train_pool), n_per_split, replace=False))]
    test = test_pool.iloc[np.sort(rng.choice(len(test_pool), n_per_split, replace=False))]

    g = np.load(graph_path)
    n = len(g["lon"])
    G_time = csr_matrix((g["time_s"], (g["u"], g["v"])), shape=(n, n))
    G_len = csr_matrix((g["len_m"], (g["u"], g["v"])), shape=(n, n))
    node_xy = xy(g["lon"], g["lat"])
    tree = cKDTree(node_xy)

    res = {"split": {"rule": "temporal: train ts < 2014-06-01T00:00Z, test ts >= it",
                     "seed": seed, "sampled_per_split": n_per_split,
                     "train_pool_valid": int(len(train_pool)), "test_pool_valid": int(len(test_pool)),
                     "test_ts_range_utc": [str(pd.to_datetime(test.ts.min(), unit="s", utc=True)),
                                           str(pd.to_datetime(test.ts.max(), unit="s", utc=True))]},
           "filter_counts_all_trips": counts}

    out = {}
    for coarse in (False, True):
        tag = "coarse_1km" if coarse else "exact_gps"
        # Coarse run reuses exactly the trips that survived the exact-GPS run.
        tr = run_split(f"train/{tag}", train, G_time, G_len, tree, node_xy, coarse)
        te = run_split(f"test/{tag}", test, G_time, G_len, tree, node_xy, coarse)
        ok_tr = np.isfinite(tr.pred_s) & (tr.pred_s > 0)
        ok_te = np.isfinite(te.pred_s) & (te.pred_s > 0)
        if not coarse:
            ok_tr &= (tr.snap_o_m <= MAX_SNAP_M) & (tr.snap_d_m <= MAX_SNAP_M)
            ok_te &= (te.snap_o_m <= MAX_SNAP_M) & (te.snap_d_m <= MAX_SNAP_M)
        tr, te = tr[ok_tr], te[ok_te]
        if not coarse:
            train, test = train.loc[tr.index], test.loc[te.index]
            tr_exact, te_exact = tr, te
        k = fit_k(tr.duration_s.values.astype(float), tr.pred_s.values)
        direct_te = te[te.trace_len_m / te.od_m <= DIRECT_RATIO]
        direct_tr = tr[tr.trace_len_m / tr.od_m <= DIRECT_RATIO]
        k_direct = fit_k(direct_tr.duration_s.values.astype(float), direct_tr.pred_s.values)
        out[tag] = {
            "train_trips_used": int(len(tr)), "test_trips_used": int(len(te)),
            "k_fitted_on_train": round(k, 3),
            "test_all_valid": block(te, k),
            "test_direct_trips": {"rule": f"trace_len / straight-line O-D <= {DIRECT_RATIO}",
                                  "train_trips_used": int(len(direct_tr)),
                                  "k_fitted_on_direct_train": round(k_direct, 3),
                                  **block(direct_te, k_direct)},
            "diagnostics_test": {
                "snap_m_p50_p90_p99": [round(float(np.percentile(np.r_[te.snap_o_m, te.snap_d_m], q)), 1)
                                       for q in (50, 90, 99)],
                "gps_trace_len_over_route_len_p10_p50_p90": [
                    round(float(np.percentile(te.trace_len_m / te.route_m, q)), 3) for q in (10, 50, 90)],
                "implied_speed_route_len_over_actual_kmh_p50": round(
                    float(np.median(te.route_m / te.duration_s * 3.6)), 1),
                "speed_limit_route_avg_kmh_p50": round(float(np.median(te.route_m / te.pred_s * 3.6)), 1),
            },
        }
        if coarse:
            # Like-for-like: exact-GPS predictions on exactly the trips that survived coarsening.
            tr_m, te_m = tr_exact.loc[tr.index], te_exact.loc[te.index]
            k_m = fit_k(tr_m.duration_s.values.astype(float), tr_m.pred_s.values)
            out[tag]["exact_gps_on_same_trips"] = {"k_fitted_on_train": round(k_m, 3), **block(te_m, k_m)}
        if not coarse:
            res["dropped_snap_or_unroutable"] = {"train": int((~ok_tr).sum()), "test": int((~ok_te).sum())}
    res["results"] = out
    res["routing_wall_seconds"] = ROUTE_SECONDS
    res["inputs"] = {"trips_parquet_bytes": os.path.getsize(trips_path),
                     "graph_npz_bytes": os.path.getsize(graph_path),
                     "all_trips_ts_range_utc": [str(pd.to_datetime(df.ts.min(), unit="s", utc=True)),
                                                str(pd.to_datetime(df.ts.max(), unit="s", utc=True))]}
    with open(out_path, "w") as f:
        json.dump(res, f, indent=2)
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main(*sys.argv[1:])
