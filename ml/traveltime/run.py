"""LB-015 end to end: graph -> LB-004 split -> route features -> models -> metrics + speed factors.

Usage (repo root): uv run python -m ml.traveltime.run [n_extra_train=150000]
Writes data/lb015/* (cache), ml/traveltime/speed_factors.json, results/m1/lb-015-metrics.json.
"""
import json
import sys
import time

import numpy as np
import pandas as pd
from scipy.optimize import least_squares

from . import ROOT, graph, trips
from .trips import GROUPS, GROUP_OF, ev

DATA, LB004 = ROOT / "data" / "lb015", ROOT / "data" / "lb004"
GRAPH = DATA / "porto_graph_attrs.npz"
FACTORS = ROOT / "ml" / "traveltime" / "speed_factors.json"
METRICS = ROOT / "results" / "m1" / "lb-015-metrics.json"
# Local-time bands (Europe/Lisbon): [start_hour, end_hour) on weekdays (Mon-Fri) and weekends.
BANDS = [("night", 0, 7), ("am_peak", 7, 10), ("midday", 10, 16), ("pm_peak", 16, 20), ("evening", 20, 24)]
BAND_NAMES = [f"{d}_{b[0]}" for d in ("weekday", "weekend") for b in BANDS]
GBT_X = [f"t_{g}" for g in GROUPS] + ["pred_s", "route_m", "n_edges", "n_junctions", "n_signals",
                                      "explicit_share", "lanes_mean", "lanes_known_share", "hour", "dow", "od_m"]
T0 = time.time()


def log(msg):
    print(f"[{time.time() - T0:6.0f}s] {msg}", flush=True)


def band(f):
    h = f.hour.values
    b = np.select([(h >= lo) & (h < hi) for _, lo, hi in BANDS], range(len(BANDS)))
    return b + len(BANDS) * (f.dow.values >= 5)


def design(f, by_band):
    """Columns: [1 (s per trip), n_signals, per-class speed-limit seconds (x band)]."""
    T = f[[f"t_{g}" for g in GROUPS]].values
    if not by_band:
        return np.c_[np.ones(len(f)), f.n_signals.values, T]
    B = np.zeros((len(f), len(BAND_NAMES) * len(GROUPS)))
    for i, b in enumerate(band(f)):
        B[i, b * len(GROUPS):(b + 1) * len(GROUPS)] = T[i]
    return np.c_[np.ones(len(f)), f.n_signals.values, B]


def fit_linear(f, by_band):
    """Non-negative robust (soft-L1, ~MAE) fit of duration on the design columns."""
    X, y = design(f, by_band), f.duration_s.values
    w0 = np.r_[60.0, 0.0, np.full(X.shape[1] - 2, 1.9)]
    return least_squares(lambda w: X @ w - y, w0, jac=lambda w: X, bounds=(0, np.inf),
                         loss="soft_l1", f_scale=60.0).x


def class_counts(f):
    """Training trips whose route spends >= 30 s at the limit on each class (per band)."""
    T = f[[f"t_{g}" for g in GROUPS]].values >= 30
    b = band(f)
    return np.array([[int(T[b == k, j].sum()) for j in range(len(GROUPS))] for k in range(len(BAND_NAMES))])


def blocks(f, preds):
    a = f.duration_s.values
    out = {name: ev.metrics(a, p) for name, p in preds.items()}
    out["by_route_length"] = {}
    for lo, hi in ev.BUCKETS:
        m = (f.route_m.values >= lo) & (f.route_m.values < hi)
        key = f"{lo / 1000:g}-{hi / 1000:g} km" if hi < 1e9 else f">={lo / 1000:g} km"
        out["by_route_length"][key] = {name: ev.metrics(a[m], p[m]) for name, p in preds.items()}
    return out


def edge_factor(g, w, b):
    """Per-edge multiplier for band b from fitted weights (as the engine would apply it)."""
    f = w[2 + b * len(GROUPS): 2 + (b + 1) * len(GROUPS)]
    return f[GROUP_OF[g["hw"]]]


def main(n_extra=150_000):
    n_extra = int(n_extra)
    DATA.mkdir(parents=True, exist_ok=True)
    METRICS.parent.mkdir(parents=True, exist_ok=True)
    if not GRAPH.exists():
        log("building graph with attributes")
        graph.build(str(LB004 / "osm" / "portugal-latest.osm.pbf"), str(GRAPH))
    ref, G = np.load(LB004 / "work" / "porto_graph.npz"), trips.Graph(GRAPH)
    assert all(np.array_equal(ref[k], G.g[k]) for k in ("u", "v", "time_s", "lon", "lat")), "graph != LB-004"
    train6k, test, extra, counts, pools = trips.lb004_split(LB004 / "work" / "trips.parquet", n_extra=n_extra)
    assert pools == (1_309_681, 129_212), pools
    feats, secs = {}, {}
    for name, d in (("train6k", train6k), ("test", test), (f"train{n_extra}", extra)):
        p = DATA / f"feat_{name}.parquet"
        if not p.exists():
            t = time.time()
            trips.build(d, G, str(GRAPH)).to_parquet(p)
            secs[f"route_features_{name}"] = round(time.time() - t, 1)
        f = pd.read_parquet(p)
        ok = np.isfinite(f.pred_s) & (f.pred_s > 0) & (f.snap_o_m <= ev.MAX_SNAP_M) & (f.snap_d_m <= ev.MAX_SNAP_M)
        feats[name] = f[ok]
        log(f"{name}: {ok.sum()} of {len(f)} trips routed")
    tr6, te, tr = feats["train6k"], feats["test"], feats[f"train{n_extra}"]
    assert len(te) == 6000

    # LB-004 baselines, reproduced.
    k = ev.fit_k(tr6.duration_s.values, tr6.pred_s.values)
    base = {"speed_limit_only": te.pred_s.values, "global_factor": k * te.pred_s.values}
    rep = {m: ev.metrics(te.duration_s.values, p) for m, p in base.items()}
    log(f"k={k:.3f} {rep}")
    assert round(k, 3) == 1.974 and rep["speed_limit_only"]["mape_pct"] == 51.5 \
        and rep["global_factor"]["mape_pct"] == 29.7, "LB-004 baseline not reproduced"
    k_big = ev.fit_k(tr.duration_s.values, tr.pred_s.values)

    # Per-class factors (exported), without and with time bands.
    w_cls, w_band = fit_linear(tr, False), fit_linear(tr, True)
    preds = dict(base, global_factor_big_train=k_big * te.pred_s.values,
                 class_factors=design(te, False) @ w_cls, class_x_time_factors=design(te, True) @ w_band)
    log(f"linear fits done; class factors {np.round(w_cls, 3)}")

    # Engine-realistic: re-route each test trip on edge times scaled by its band's factors.
    t = time.time()
    so, oi = G.tree.query(ev.xy(test.loc[te.index].o_lon, test.loc[te.index].o_lat))
    _, di = G.tree.query(ev.xy(test.loc[te.index].d_lon, test.loc[te.index].d_lat))
    times = [G.g["time_s"] * edge_factor(G.g, w_band, b) for b in range(len(BAND_NAMES))]
    res = trips.route_all(str(GRAPH), oi, di, bands=band(te), times=times)
    preds["class_x_time_factors_rerouted"] = np.array([w_band[0] + tt + w_band[1] * ns for _, tt, _, _, ns in res])
    secs["reroute_test"] = round(time.time() - t, 1)
    log("re-routing done")

    # Gradient-boosted trees (trip level, not exported): target log(actual / speed-limit ETA).
    from sklearn.ensemble import HistGradientBoostingRegressor  # here: keeps spawned routing workers light
    t = time.time()
    gbt = HistGradientBoostingRegressor(loss="absolute_error", max_iter=1000, learning_rate=0.05,
                                        early_stopping=True, validation_fraction=0.1, random_state=0)
    gbt.fit(tr[GBT_X], np.log(tr.duration_s / tr.pred_s))
    preds["gbt"] = te.pred_s.values * np.exp(gbt.predict(te[GBT_X]))
    secs["gbt_fit"] = round(time.time() - t, 1)
    log(f"gbt: {gbt.n_iter_} iters")

    cnt = class_counts(tr)
    factors = {
        "version": 1, "source": "LB-015, Porto taxi trips Jul 2013 - May 2014 (train split only)",
        "apply": "edge_time_s = (len_m / (speed_limit_kmh / 3.6)) * factor[band][class]; "
                 "trip_eta_s = sum(edge_time_s) + trip_constant_s + signal_penalty_s * n_traffic_signal_nodes",
        "note": "Effective factors fitted on O-D shortest speed-limit routes (not map-matched), so they absorb "
                "route choice, turns and stops. Speed-limit defaults as in LB-004 build_graph.py.",
        "classes": {g: [c for c, k2 in zip(graph.CLASSES, GROUP_OF) if k2 == i] for i, g in enumerate(GROUPS)},
        "bands_local_time": {"tz": "Europe/Lisbon", "weekday": "Mon-Fri", "weekend": "Sat-Sun",
                             "hours": {b: [lo, hi] for b, lo, hi in BANDS}},
        "all_day": {"trip_constant_s": round(w_cls[0], 1), "signal_penalty_s": round(w_cls[1], 1),
                    "factor": {g: round(w_cls[2 + i], 3) for i, g in enumerate(GROUPS)}},
        "by_band": {"trip_constant_s": round(w_band[0], 1), "signal_penalty_s": round(w_band[1], 1),
                    "factor": {bn: {g: round(w_band[2 + b * len(GROUPS) + i], 3)
                                    for i, g in enumerate(GROUPS)} for b, bn in enumerate(BAND_NAMES)},
                    "train_trips_with_30s_on_class": {bn: dict(zip(GROUPS, map(int, cnt[b])))
                                                      for b, bn in enumerate(BAND_NAMES)}},
    }
    FACTORS.write_text(json.dumps(factors, indent=1) + "\n")
    direct = (test.loc[te.index].trace_len_m / test.loc[te.index].od_m <= ev.DIRECT_RATIO).values
    out = {"k_lb004_train6k": round(k, 3), "k_big_train": round(k_big, 3),
           "train_trips_used": int(len(tr)), "test_trips_used": int(len(te)),
           "filter_counts_all_trips": counts, "pools_train_test": pools,
           "test_all_valid": blocks(te, preds),
           "test_direct_trips": {name: ev.metrics(te.duration_s.values[direct], p[direct])
                                 for name, p in preds.items()},
           "gbt": {"n_iter": int(gbt.n_iter_), "features": GBT_X},
           "train_route_share_of_speed_limit_time": {
               g: round(float(tr[f"t_{g}"].sum() / tr.pred_s.sum()), 4) for g in GROUPS},
           "seconds": secs, "wall_seconds_total": round(time.time() - T0, 1)}
    METRICS.write_text(json.dumps(out, indent=1) + "\n")
    for name in preds:
        print(f"{name:32s} {out['test_all_valid'][name]}")


if __name__ == "__main__":
    main(*sys.argv[1:])
