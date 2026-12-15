"""Compare Lowbridge routes with reference routers on any list of trip pairs (LB-192; reuse for TomTom and cost-fix stories).

  data/lb192/venv/bin/python scripts/rq/compare.py --trips tests/rq/trips500.json --out data/lb192/run1

Needs the venv from scripts/rq/routers.sh (shapely, pyproj, pyvalhalla) and, for OSRM, `scripts/rq/routers.sh start`.
Trips: the JSON of tests/rq/trips500.json (a list, or {"trips": [...]}; each {id, stratum, mode car|truck, origin{lat,lon},
destination{lat,lon}}), or a CSV with columns id,stratum,mode,s_lat,s_lon,t_lat,t_lon (stratum and mode optional).
Writes <out>.csv (one row per trip) and <out>.json (rows plus per-stratum summary). Per reference router: time_s, km,
time_ratio (lowbridge / reference) and overlap = share of the Lowbridge route's length within 15 m of the reference route.
Reference route geometry is only held in memory, never written.

Add a reference: write a function trip -> {"time_s", "km", "line": [(lon, lat), ...]} or None and register it in PROVIDERS.
"""
import argparse
import csv
import json
import subprocess
import tempfile
import urllib.request
from collections import Counter
from pathlib import Path

import numpy as np
from pyproj import Transformer
from shapely.geometry import LineString

import tomtom as tt  # LB-196: TomTom Routing reference (stdlib only; see scripts/rq/tomtom.py for the terms rules)

ROOT = Path(__file__).resolve().parents[2]
DEPART = "2026-12-16T10:00:00-05:00"  # a Wednesday morning, sent to Lowbridge (conditional restrictions). OSRM and Valhalla here have no time data (no timezone db built), so they ignore it
OVERLAP_M = 15.0
TO_M = Transformer.from_crs(4326, 5070, always_xy=True)  # NAD83 / Conus Albers, metres


def load_trips(path):
    p = Path(path)
    if p.suffix == ".csv":
        out = []
        for r in csv.DictReader(open(p)):
            out.append({"id": r["id"], "stratum": r.get("stratum", ""), "mode": r.get("mode") or "car",
                        "origin": {"lat": float(r["s_lat"]), "lon": float(r["s_lon"])},
                        "destination": {"lat": float(r["t_lat"]), "lon": float(r["t_lon"])}})
        return out, {}
    d = json.load(open(p))
    return (d["trips"], d.get("truck_profile", {})) if isinstance(d, dict) else (d, {})


def project(line):
    x, y = TO_M.transform([c[0] for c in line], [c[1] for c in line])
    return LineString(list(zip(x, y)))


def overlap(lb_line, ref_line):
    a, b = project(lb_line), project(ref_line)
    return a.intersection(b.buffer(OVERLAP_M)).length / a.length if a.length else float("nan")


def decode_polyline6(s):
    out, i, lat, lon = [], 0, 0, 0
    while i < len(s):
        for k in (0, 1):
            shift = result = 0
            while True:
                b = ord(s[i]) - 63
                i += 1
                result |= (b & 31) << shift
                shift += 5
                if b < 32:
                    break
            d = ~(result >> 1) if result & 1 else result >> 1
            if k == 0:
                lat += d
            else:
                lon += d
        out.append((lon / 1e6, lat / 1e6))
    return out


def lowbridge(trips, truck, graph, engine, options=None, engine_args=()):
    """Route every trip in one `lowbridge-route batch` process. `options` (LB-197) are merged into each request's options,
    e.g. {"intersection_costs": true}; `engine_args` go to the engine, e.g. ["--intersection-costs", "params.json"]."""
    with tempfile.TemporaryDirectory() as td:
        req, resp = Path(td, "r.jsonl"), Path(td, "o.jsonl")
        with open(req, "w") as f:
            for t in trips:
                r = {"origin": t["origin"], "destination": t["destination"], "departure_time": DEPART, "options": {"cost_model": "base", **(options or {})}}
                if t["mode"] == "truck":
                    r["vehicle"] = truck
                f.write(json.dumps(r) + "\n")
        subprocess.run([engine, "batch", graph, str(req), str(resp), *engine_args], check=True, stdout=subprocess.DEVNULL)
        res = []
        for line in open(resp):
            d = json.loads(line)
            if d.get("status") != "ok":
                res.append(None)
                continue
            r = d["route"]
            res.append({"time_s": r["duration_s"], "km": r["distance_m"] / 1000, "line": [tuple(c) for c in r["geometry"]["coordinates"]],
                        "warnings": sorted({w["code"] for w in r["warnings"]})})
        return res


def osrm_provider(url):
    def route(t):
        o, d = t["origin"], t["destination"]
        u = f"{url}/route/v1/driving/{o['lon']},{o['lat']};{d['lon']},{d['lat']}?overview=full&geometries=geojson&alternatives=false&steps=false"
        try:
            j = json.load(urllib.request.urlopen(u, timeout=120))
        except Exception:
            return None
        if j.get("code") != "Ok":
            return None
        r = j["routes"][0]
        return {"time_s": r["duration"], "km": r["distance"] / 1000, "line": [tuple(c) for c in r["geometry"]["coordinates"]]}
    return route


def valhalla_provider(config, truck):
    from valhalla import Actor
    actor = Actor(config)

    def route(t):
        o, d = t["origin"], t["destination"]
        req = {"locations": [{"lat": o["lat"], "lon": o["lon"]}, {"lat": d["lat"], "lon": d["lon"]}], "costing": "auto",
               "directions_options": {"units": "kilometers"}}
        if t["mode"] == "truck":  # Valhalla wants tonnes
            req["costing"] = "truck"
            req["costing_options"] = {"truck": {"height": truck["height_m"], "width": truck["width_m"], "length": truck["length_m"],
                                                "weight": truck["weight_kg"] / 1000, "axle_load": truck["axle_load_kg"] / 1000,
                                                "hazmat": truck.get("hazmat", False)}}
        try:
            j = json.loads(actor.route(json.dumps(req)))
        except Exception:
            return None
        leg = j["trip"]["legs"][0]
        return {"time_s": j["trip"]["summary"]["time"], "km": j["trip"]["summary"]["length"], "line": decode_polyline6(leg["shape"])}
    return route


def pct(v, p):
    return float(np.percentile(v, p)) if len(v) else None


def summarize(rows, refs):
    out = {}
    for stratum in sorted({r["stratum"] for r in rows}) + ["all"]:
        for mode in ("car", "truck"):
            sel = [r for r in rows if (stratum == "all" or r["stratum"] == stratum) and r["mode"] == mode]
            if not sel:
                continue
            s = {"n": len(sel)}
            for ref in refs:
                for k in ("time_ratio", "dist_ratio", "overlap", "typical_time_ratio"):
                    v = [r[f"{ref}_{k}"] for r in sel if r.get(f"{ref}_{k}") is not None]
                    s[f"{ref}_{k}"] = {"n": len(v), "p10": pct(v, 10), "median": pct(v, 50), "p90": pct(v, 90)}
            out[f"{stratum}/{mode}"] = s
    return out


OUTLIER_TIME_BAND = (0.5, 2.0)  # ours / TomTom traffic-off outside this band is an outlier (LB-196)
OUTLIER_OVERLAP = 0.5


def tomtom_extras(rows):
    """LB-196 pass-bar numbers: share of trips within 10% of TomTom traffic-off and sharing >= 80% of length, per stratum."""
    out = {}
    for stratum in sorted({r["stratum"] for r in rows}) + ["all"]:
        for mode in ("car", "truck"):
            sel = [r for r in rows if (stratum == "all" or r["stratum"] == stratum) and r["mode"] == mode and r.get("tomtom_overlap") is not None]
            if not sel:
                continue
            out[f"{stratum}/{mode}"] = {
                "n": len(sel),
                "share_within_10pct": round(sum(abs(r["tomtom_time_ratio"] - 1) <= 0.1 for r in sel) / len(sel), 4),
                "share_overlap_ge_80pct": round(sum(r["tomtom_overlap"] >= 0.8 for r in sel) / len(sel), 4)}
    return out


def tomtom_outliers(rows):
    """Trip ids whose time ratio is outside the band or whose overlap is low. Only our own route numbers are kept."""
    out = []
    for r in rows:
        if r.get("tomtom_time_ratio") is None:
            continue
        why = []
        if not OUTLIER_TIME_BAND[0] <= r["tomtom_time_ratio"] <= OUTLIER_TIME_BAND[1]:
            why.append("time")
        if r["tomtom_overlap"] < OUTLIER_OVERLAP:
            why.append("overlap")
        if why:
            out.append({"id": r["id"], "stratum": r["stratum"], "mode": r["mode"], "lb_time_s": r["lb_time_s"], "lb_km": r["lb_km"],
                        "lb_warnings": r["lb_warnings"], "why": why})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--trips", required=True)
    ap.add_argument("--out", required=True, help="output prefix; writes .csv and .json (with tomtom: .aggregate.json only)")
    ap.add_argument("--graph", default=str(ROOT / "data/m5/north-carolina.graph"))
    ap.add_argument("--engine", default=str(ROOT / "engine/swift/LowbridgeEngine/.build/release/lowbridge-route"))
    ap.add_argument("--refs", default="osrm,valhalla", help="comma list of reference routers: osrm, valhalla, tomtom")
    ap.add_argument("--osrm-url", default="http://127.0.0.1:5101")
    ap.add_argument("--valhalla-config", default=str(ROOT / "data/lb192/valhalla/valhalla.json"))
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--options", help='JSON merged into every Lowbridge request\'s options, e.g. \'{"intersection_costs": true}\' (LB-197)')
    ap.add_argument("--intersection-costs", help="IntersectionParams JSON passed to the engine (LB-197 tuning)")
    ap.add_argument("--ids", default="", help="comma list of trip ids to run (smoke tests)")
    a = ap.parse_args()
    trips, truck = load_trips(a.trips)
    if a.ids:
        want = set(a.ids.split(","))
        trips = [t for t in trips if t["id"] in want]
    if a.limit:
        trips = trips[:a.limit]
    refs = a.refs.split(",")
    tomtom_client = tt.TomTomClient(tt.read_key()) if "tomtom" in refs else None  # key read here, once, in this process
    errors = Counter()

    def guarded(prov):
        def route(t):
            try:
                return prov(t)
            except (tt.TomTomError, tt.BudgetExhausted) as e:
                errors[str(e)] += 1
                return None
        return route

    PROVIDERS = {"osrm": lambda: osrm_provider(a.osrm_url), "valhalla": lambda: valhalla_provider(a.valhalla_config, truck),
                 "tomtom": lambda: guarded(tt.tomtom_provider(tomtom_client, truck_profile=truck, depart_at=DEPART))}
    providers = {r: PROVIDERS[r]() for r in refs}
    lb = lowbridge(trips, truck, a.graph, a.engine, json.loads(a.options) if a.options else None,
                   ["--intersection-costs", a.intersection_costs] if a.intersection_costs else [])
    rows = []
    for i, (t, mine) in enumerate(zip(trips, lb)):
        row = {"id": t["id"], "stratum": t["stratum"], "mode": t["mode"], "s_lat": t["origin"]["lat"], "s_lon": t["origin"]["lon"],
               "t_lat": t["destination"]["lat"], "t_lon": t["destination"]["lon"],
               "lb_time_s": mine and round(mine["time_s"], 1), "lb_km": mine and round(mine["km"], 3),
               "lb_warnings": ";".join(mine["warnings"]) if mine else "no_route"}
        for name, prov in providers.items():
            ref = prov(t) if mine else None
            row[f"{name}_time_s"] = ref and round(ref["time_s"], 1)
            row[f"{name}_km"] = ref and round(ref["km"], 3)
            row[f"{name}_time_ratio"] = ref and round(mine["time_s"] / ref["time_s"], 4)
            row[f"{name}_dist_ratio"] = ref and round(mine["km"] / ref["km"], 4)
            row[f"{name}_overlap"] = ref and round(overlap(mine["line"], ref["line"]), 4)
            if ref and ref.get("typical_s"):  # TomTom historic traffic for the departure time (same call)
                row[f"{name}_typical_time_ratio"] = round(mine["time_s"] / ref["typical_s"], 4)
        rows.append(row)
        if (i + 1) % 25 == 0:
            print(f"{i + 1}/{len(trips)}", flush=True)
    summary = summarize(rows, refs)
    if tomtom_client:
        # TomTom responses are only ever held in memory. The run writes aggregates and outlier ids (our own route data) only;
        # no per-trip CSV or JSON, since those rows carry TomTom times and ratios.
        agg = {"depart": DEPART, "overlap_m": OVERLAP_M, "refs": refs, "trips": len(trips), "summary": summary,
               "tomtom_pass_bar": tomtom_extras(rows), "tomtom_outliers": tomtom_outliers(rows),
               "tomtom_calls": tomtom_client.calls, "tomtom_retries": tomtom_client.retries, "tomtom_errors": dict(errors)}
        json.dump(agg, open(a.out + ".aggregate.json", "w"), indent=1)
        print(f"wrote {a.out}.aggregate.json (TomTom: {tomtom_client.calls} calls, {tomtom_client.retries} retries, {sum(errors.values())} failed trips)")
        return
    with open(a.out + ".csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows({k: ("" if v is None else v) for k, v in r.items()} for r in rows)
    json.dump({"depart": DEPART, "overlap_m": OVERLAP_M, "refs": refs, "truck_profile": truck, "rows": rows, "summary": summary},
              open(a.out + ".json", "w"), indent=1)
    print("wrote", a.out + ".csv/.json")


if __name__ == "__main__":
    main()
