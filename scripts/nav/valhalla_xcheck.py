"""NAV-7: cross-check about 100 US trips against a second router, Valhalla (the official `pyvalhalla` wheel, no account, no cost).

  uv run --with pyvalhalla==3.9.3 --with osmium --with numpy --with shapely --with pyproj --with pmtiles \\
      python scripts/nav/valhalla_xcheck.py [--work data/nav7] [--per-region 34]

For three multi-state regions the filtered OSM extracts of the same date as the cells (data/ww20/filt) are merged, Valhalla tiles are built
from them, and trips with both ends in the region (the seeded set's own trips first, then more of the same kind) are routed by
Lowbridge from the published cells (same corridor rule as the main run) and by Valhalla `auto` costing (`truck` for the truck trips).
Per trip: time and distance ratio and the share of Lowbridge's route within 15 m of Valhalla's (scripts/rq/compare.py's definition).
Valhalla has no time zones or traffic here, as in LB-192, so the median time ratio has a known offset; read the table against
results/rq/LB-192.md. A trip is "differs" when overlap is under 60% and the time differs by more than 20%, as in LB-192.
Resumable: merged files, tiles and Lowbridge rows are kept.
"""
import argparse
import csv
import json
import random
import subprocess
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "scripts" / "rq"))
import us_sanity as U  # noqa: E402
import compare as C  # noqa: E402

REGIONS = {
    "new-england": ["connecticut", "rhode-island", "massachusetts", "new-hampshire", "vermont"],
    "mid-atlantic": ["new-jersey", "delaware", "maryland", "district-of-columbia", "virginia", "west-virginia"],
    "pacific-northwest": ["washington", "oregon", "idaho"],
}


def merge(work, name, states, filt):
    import osmium
    out = work / "xcheck" / f"{name}.osm.pbf"
    if out.exists():
        return out
    out.parent.mkdir(parents=True, exist_ok=True)
    mr = osmium.MergeInputReader()
    for s in states:
        mr.add_file(str(filt / f"{s}.osm.pbf"))
    w = osmium.SimpleWriter(str(out), overwrite=True)
    mr.apply(w, simplify=True)
    w.close()
    return out


def build_tiles(work, name, pbf):
    import valhalla
    d = work / "xcheck" / name
    cfg = d / "valhalla.json"
    sp = Path(valhalla.__file__).parent
    if not cfg.exists():
        d.mkdir(parents=True, exist_ok=True)
        text = subprocess.run([sys.executable, "-m", "valhalla.valhalla_build_config", "--mjolnir-tile-dir", str(d / "tiles"),
                               "--mjolnir-timezone", str(d / "tz.sqlite"), "--mjolnir-admin", str(d / "admin.sqlite"),
                               "--mjolnir-transit-dir", str(d / "transit"), "--mjolnir-include-bicycle", "false",
                               "--mjolnir-include-pedestrian", "false", "--mjolnir-data-processing-use-admin-db", "false"],
                              capture_output=True, text=True, check=True).stdout
        cfg.write_text(text.replace("\"color\": true", "\"color\": false"))
    if not (d / "tiles" / "2").exists():
        subprocess.run([str(sp / "bin" / "valhalla_build_tiles"), "-c", str(cfg), str(pbf)], check=True)
    return cfg


def region_trips(all_trips, pools, states, n, seed):
    ss = set(states)
    own = [t for t in all_trips if t["origin_state"] in ss and t["dest_state"] in ss and t["expect"] == "route"
           and t["stratum"] not in ("ferry", "truck-lowbridge-car")]
    own = [t for t in own if t["mode"] != "truck"][:max(0, n - 4)] + [t for t in own if t["mode"] == "truck"][:4]
    rng = random.Random(seed)
    pts = [U.pt(p, s) for s in states for b in ("mid", "minor") for p in pools[s]["samples"][b] if p[-1] == 0]
    k = 0
    while len(own) < n and k < 5000:
        k += 1
        o, d = rng.choice(pts), rng.choice(pts)
        km = U.hav_m((o["lat"], o["lon"]), (d["lat"], d["lon"])) / 1000
        if 15 <= km <= 250:
            own.append({"id": f"xcheck-{len(own):03d}-{states[0][:3]}", "stratum": "xcheck", "mode": "car", "expect": "route",
                        "origin": {"lat": o["lat"], "lon": o["lon"]}, "destination": {"lat": d["lat"], "lon": d["lon"]},
                        "origin_state": o["state"], "dest_state": d["state"]})
    return own[:n]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--work", default=str(ROOT / "data/nav7"))
    p.add_argument("--filt", default=str(ROOT / "data/ww20/filt"))
    p.add_argument("--per-region", type=int, default=34)
    p.add_argument("--jobs", type=int, default=3)
    p.add_argument("--out", default=str(ROOT / "results/nav/NAV-7-xcheck.csv"))
    a = p.parse_args()
    work = Path(a.work)
    all_trips = json.loads(U.TRIPS_FILE.read_text())["trips"]
    pools = U.load_pool(work)
    rows_out = []
    for name, states in REGIONS.items():
        pbf = merge(work, name, states, Path(a.filt))
        cfg = build_tiles(work, name, pbf)
        trips = region_trips(all_trips, pools, states, a.per_region, U.SEED)
        ours = U.run_set(work, trips, U.APP_CONFIG, a.jobs, f"xcheck-{name}")
        route = C.valhalla_provider(str(cfg), U.TRUCK)
        for t in trips:
            r = ours.get(t["id"], {})
            v = route(t)
            row = {"id": t["id"], "region": name, "stratum": t["stratum"], "mode": t["mode"], "lb_status": r.get("status", "missing"),
                   "lb_error": r.get("error", ""), "valhalla": "route" if v else "no route"}
            if r.get("status") == "ok" and v:
                lb_time, lb_km = r["duration_s"], r["distance_m"] / 1000
                row.update(lb_min=round(lb_time / 60, 1), val_min=round(v["time_s"] / 60, 1), time_ratio=round(lb_time / v["time_s"], 3),
                           lb_km=round(lb_km, 1), val_km=round(v["km"], 1), dist_ratio=round(lb_km / v["km"], 3),
                           overlap=round(float(C.overlap(C.LineString(r["geometry"]), C.LineString(v["line"]))), 3))
                row["differs"] = int(row["overlap"] < .6 and abs(row["time_ratio"] - 1) > .2)
            rows_out.append(row)
            print(row, flush=True)
    keys = sorted({k for r in rows_out for k in r}, key=lambda k: (k not in ("id", "region", "stratum", "mode"), k))
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    with open(a.out, "w", newline="") as f:
        w = csv.DictWriter(f, keys)
        w.writeheader()
        w.writerows(rows_out)
    ok = [r for r in rows_out if "overlap" in r]
    summ = {"trips": len(rows_out), "both_route": len(ok), "valhalla_only": sum(r["valhalla"] == "route" and r["lb_status"] != "ok" for r in rows_out),
            "lowbridge_only": sum(r["valhalla"] != "route" and r["lb_status"] == "ok" for r in rows_out),
            "differs": sum(r["differs"] for r in ok),
            "time_ratio_p10_p50_p90": [float(np.percentile([r["time_ratio"] for r in ok], q)) for q in (10, 50, 90)] if ok else None,
            "dist_ratio_p10_p50_p90": [float(np.percentile([r["dist_ratio"] for r in ok], q)) for q in (10, 50, 90)] if ok else None,
            "overlap_p10_p50_p90": [float(np.percentile([r["overlap"] for r in ok], q)) for q in (10, 50, 90)] if ok else None,
            "overlap_ge_80": sum(r["overlap"] >= .8 for r in ok)}
    (work / "xcheck" / "summary.json").write_text(json.dumps(summ, indent=1))
    print(json.dumps(summ, indent=1))


if __name__ == "__main__":
    main()
