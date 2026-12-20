#!/usr/bin/env python3
"""Score a snapped route against a PL-3 sketch (see scripts/pl3/README.md).

Usage (repo root):
    uv run scripts/pl3/score_sketch.py --sketch results/pl3/sketches/01-raleigh-durham.json --route ROUTE.json
    uv run scripts/pl3/score_sketch.py --self-test

Exit codes: 0 = pass, 1 = fail, 2 = bad input or self-test failure.
"""
import argparse
import json
import math
import sys

import numpy as np

R = 6371008.8
SKETCH_SCHEMA = "lowbridge.sketch.v1"
SAMPLE_M = 25.0          # resampling step for the distance measures
CHUNK = 128              # rows per numpy block, bounds memory
THRESHOLDS = {"mean_m": 500.0, "hausdorff_m": 1500.0, "detour_ratio": 1.5}


def read_points(points, label):
    if not isinstance(points, list) or len(points) < 2:
        raise ValueError(f"{label}: need at least 2 points")
    out = []
    for p in points:
        if not (isinstance(p, list) and len(p) == 2 and all(isinstance(v, (int, float)) for v in p)):
            raise ValueError(f"{label}: point {p!r} is not [lat, lon]")
        lat, lon = float(p[0]), float(p[1])
        if not (-90 <= lat <= 90 and -180 <= lon <= 180) or math.isnan(lat) or math.isnan(lon):
            raise ValueError(f"{label}: point {p!r} out of WGS84 range")
        out.append((lat, lon))
    return out


def read_sketch(path):
    with open(path) as f:
        doc = json.load(f)
    if not isinstance(doc, dict) or doc.get("schema") != SKETCH_SCHEMA:
        raise ValueError(f"{path}: schema must be {SKETCH_SCHEMA!r}")
    return doc.get("name", path), read_points(doc.get("points"), str(path))


def read_route(path):
    """Accept {"points": [[lat, lon], ...]} or a bare [[lat, lon], ...] list."""
    with open(path) as f:
        doc = json.load(f)
    pts = doc.get("points") if isinstance(doc, dict) else doc
    return read_points(pts, str(path))


def haversine_m(a, b):
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp, dl = p2 - p1, math.radians(b[1] - a[1])
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(min(1.0, math.sqrt(h)))


def length_m(pts):
    return sum(haversine_m(a, b) for a, b in zip(pts, pts[1:]))


def to_plane(pts, lat0, lon0):
    """Local equirectangular metres. Error is well under 1% over the 300 km scale used here."""
    c = math.cos(math.radians(lat0))
    return np.array([[R * math.radians(lon - lon0) * c, R * math.radians(lat - lat0)] for lat, lon in pts])


def resample(xy, step):
    seg = np.hypot(*np.diff(xy, axis=0).T)
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    total = cum[-1]
    if total == 0:
        return xy[:1]
    s = np.arange(0.0, total, step)
    s = np.append(s, total)
    return np.column_stack([np.interp(s, cum, xy[:, 0]), np.interp(s, cum, xy[:, 1])])


def dist_to_polyline(samples, poly):
    """Distance in metres from each sample point to the nearest point on the polyline."""
    a = poly[:-1] if len(poly) > 1 else poly
    b = poly[1:] if len(poly) > 1 else poly
    ab = b - a
    len2 = np.maximum((ab ** 2).sum(axis=1), 1e-12)
    out = np.empty(len(samples))
    for i in range(0, len(samples), CHUNK):
        p = samples[i:i + CHUNK]
        ap = p[:, None, :] - a[None, :, :]
        t = np.clip((ap * ab[None, :, :]).sum(axis=2) / len2[None, :], 0.0, 1.0)
        closest = a[None, :, :] + t[:, :, None] * ab[None, :, :]
        out[i:i + CHUNK] = np.hypot(*(p[:, None, :] - closest).transpose(2, 0, 1)).min(axis=1)
    return out


def score(sketch_pts, route_pts):
    lat0 = (sketch_pts[0][0] + route_pts[0][0]) / 2
    lon0 = (sketch_pts[0][1] + route_pts[0][1]) / 2
    sk = resample(to_plane(sketch_pts, lat0, lon0), SAMPLE_M)
    rt = resample(to_plane(route_pts, lat0, lon0), SAMPLE_M)
    d_sk = dist_to_polyline(sk, rt)   # sketch -> route
    d_rt = dist_to_polyline(rt, sk)   # route -> sketch
    sk_len = length_m(sketch_pts)
    rt_len = length_m(route_pts)
    mean_m = (d_sk.mean() + d_rt.mean()) / 2
    hausdorff_m = max(d_sk.max(), d_rt.max())
    ratio = rt_len / sk_len if sk_len > 0 else float("inf")
    checks = {
        "mean_m": bool(mean_m <= THRESHOLDS["mean_m"]),
        "hausdorff_m": bool(hausdorff_m <= THRESHOLDS["hausdorff_m"]),
        "detour_ratio": bool(ratio <= THRESHOLDS["detour_ratio"]),
    }
    return {
        "sketch_length_m": round(sk_len, 1),
        "route_length_m": round(rt_len, 1),
        "mean_m": round(float(mean_m), 1),
        "sketch_to_route_mean_m": round(float(d_sk.mean()), 1),
        "route_to_sketch_mean_m": round(float(d_rt.mean()), 1),
        "sketch_to_route_max_m": round(float(d_sk.max()), 1),
        "route_to_sketch_max_m": round(float(d_rt.max()), 1),
        "hausdorff_m": round(float(hausdorff_m), 1),
        "detour_ratio": round(float(ratio), 3),
        "checks": checks,
        "pass": all(checks.values()),
    }


def self_test():
    """Synthetic 20 km east-west sketch with known answers for each case."""
    base_lat, lon_start, step = 35.5, -79.0, 0.0045
    sketch = [(base_lat + 0.0008 * math.sin(i), lon_start + i * step) for i in range(0, 100)]
    dlat_200m = 200.0 / R * 180.0 / math.pi
    dlat_6km = 6000.0 / R * 180.0 / math.pi
    mid = len(sketch) // 2
    cases = [
        ("identical route", sketch, True),
        ("route 200 m north of sketch", [(la + dlat_200m, lo) for la, lo in sketch], True),
        ("6 km spur into the wrong road",
         sketch[:mid] + [(sketch[mid][0] + dlat_6km, sketch[mid][1])] + sketch[mid:], False),
        ("route covers only first half", sketch[:mid], False),
    ]
    failures = []
    print(f"{'case':36s} {'mean_m':>8s} {'haus_m':>9s} {'ratio':>6s}  result")
    for name, route, want_pass in cases:
        m = score(sketch, route)
        ok = m["pass"] == want_pass
        if name == "route 200 m north of sketch":
            ok = ok and abs(m["mean_m"] - 200.0) < 10.0
        if name == "identical route":
            ok = ok and m["mean_m"] < 0.5 and m["hausdorff_m"] < 0.5
        print(f"{name:36s} {m['mean_m']:8.1f} {m['hausdorff_m']:9.1f} {m['detour_ratio']:6.3f}  "
              f"{'PASS' if m['pass'] else 'FAIL'} (expected {'PASS' if want_pass else 'FAIL'}) "
              f"{'ok' if ok else 'MISMATCH'}")
        if not ok:
            failures.append(name)
    if failures:
        print("self-test FAILED:", ", ".join(failures))
        return 2
    print("self-test OK")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--sketch", help="sketch JSON (lowbridge.sketch.v1)")
    ap.add_argument("--route", help="snapped route JSON: {\"points\": [[lat, lon], ...]} or a bare list")
    ap.add_argument("--json", action="store_true", help="print the metrics as JSON only")
    ap.add_argument("--self-test", action="store_true", help="run the synthetic-route self-test")
    args = ap.parse_args(argv)

    if args.self_test:
        return self_test()
    if not (args.sketch and args.route):
        ap.error("--sketch and --route are required (or use --self-test)")
    try:
        name, sk = read_sketch(args.sketch)
        rt = read_route(args.route)
    except (OSError, ValueError, json.JSONDecodeError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    m = score(sk, rt)
    m["sketch"] = name
    m["thresholds"] = THRESHOLDS
    if args.json:
        print(json.dumps(m, indent=2))
    else:
        verdict = "PASS" if m["pass"] else "FAIL"
        print(f"{name}: {verdict}")
        print(f"  mean (symmetric)   {m['mean_m']:9.1f} m   limit <= {THRESHOLDS['mean_m']:.0f}")
        print(f"  Hausdorff max      {m['hausdorff_m']:9.1f} m   limit <= {THRESHOLDS['hausdorff_m']:.0f}")
        print(f"  detour ratio       {m['detour_ratio']:9.3f}     limit <= {THRESHOLDS['detour_ratio']}")
        print(f"  sketch->route mean {m['sketch_to_route_mean_m']:.1f} m, max {m['sketch_to_route_max_m']:.1f} m")
        print(f"  route->sketch mean {m['route_to_sketch_mean_m']:.1f} m, max {m['route_to_sketch_max_m']:.1f} m")
        print(f"  lengths: sketch {m['sketch_length_m']:.0f} m, route {m['route_length_m']:.0f} m")
    return 0 if m["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
