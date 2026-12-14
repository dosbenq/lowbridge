"""LB-004 step 1: Porto taxi train.csv(.zip) -> per-trip summary parquet.

Usage: uv run python -I prep_trips.py <train.csv.zip> <out.parquet> [<out_meta.json>]

Per trip keeps: ids, call type, start timestamp, missing-data flag, number of
GPS points, duration = (n_points - 1) * 15 s (dataset docs: one point every
15 s), first/last point, GPS trace length, straight-line O-D distance, max
implied speed between consecutive points, and whether all points are inside
the Porto-metro bbox used for the road graph.
"""
import json
import sys

import numpy as np
import pandas as pd

BBOX = (-8.75, 41.05, -8.45, 41.30)  # lon_min, lat_min, lon_max, lat_max
R = 6371008.8


def hav(lon1, lat1, lon2, lat2):
    lon1, lat1, lon2, lat2 = map(np.radians, (lon1, lat1, lon2, lat2))
    a = np.sin((lat2 - lat1) / 2) ** 2 + np.cos(lat1) * np.cos(lat2) * np.sin((lon2 - lon1) / 2) ** 2
    return 2 * R * np.arcsin(np.sqrt(a))


def summarise(chunk):
    rows = []
    for tid, taxi, ct, ts, miss, poly in zip(chunk.TRIP_ID, chunk.TAXI_ID, chunk.CALL_TYPE,
                                              chunk.TIMESTAMP, chunk.MISSING_DATA, chunk.POLYLINE):
        pts = json.loads(poly)
        n = len(pts)
        if n < 2:
            rows.append((tid, taxi, ct, ts, miss, n) + (np.nan,) * 9)
            continue
        a = np.asarray(pts, dtype=np.float64)
        lon, lat = a[:, 0], a[:, 1]
        step = hav(lon[:-1], lat[:-1], lon[1:], lat[1:])
        inside = bool(((lon >= BBOX[0]) & (lon <= BBOX[2]) & (lat >= BBOX[1]) & (lat <= BBOX[3])).all())
        rows.append((tid, taxi, ct, ts, miss, n, lon[0], lat[0], lon[-1], lat[-1],
                     float(step.sum()), float(hav(lon[0], lat[0], lon[-1], lat[-1])),
                     float(step.max() / 15 * 3.6), float(inside), 0.0))
    return rows


def main(src, out, meta=None):
    cols = ["trip_id", "taxi_id", "call_type", "ts", "missing_data", "n_pts",
            "o_lon", "o_lat", "d_lon", "d_lat", "trace_len_m", "od_m",
            "max_step_kmh", "all_in_bbox", "_pad"]
    parts = []
    reader = pd.read_csv(src, compression="zip", chunksize=100_000,
                         dtype={"TRIP_ID": str, "MISSING_DATA": str, "POLYLINE": str})
    total = 0
    for chunk in reader:
        parts.append(pd.DataFrame(summarise(chunk), columns=cols))
        total += len(chunk)
        print(f"{total} rows", flush=True)
    df = pd.concat(parts, ignore_index=True).drop(columns="_pad")
    df["missing_data"] = df["missing_data"].astype(str).str.lower() == "true"
    df["duration_s"] = (df["n_pts"] - 1) * 15
    df.to_parquet(out, index=False)
    print(f"wrote {len(df)} trips to {out}")
    if meta:
        import os
        m = {"source": os.path.basename(src), "source_bytes": os.path.getsize(src),
             "rows": int(len(df)), "taxis": int(df.taxi_id.nunique()),
             "ts_range_utc": [str(pd.to_datetime(df.ts.min(), unit="s", utc=True)),
                              str(pd.to_datetime(df.ts.max(), unit="s", utc=True))]}
        with open(meta, "w") as f:
            json.dump(m, f, indent=2)
        print(m)


if __name__ == "__main__":
    main(*sys.argv[1:4])
