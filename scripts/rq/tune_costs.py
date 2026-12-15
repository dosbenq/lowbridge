"""Tune and evaluate the turn and intersection costs (LB-197) on the 500 LB-192 trips, against Valhalla (and OSRM for shape).

  data/lb192/venv/bin/python scripts/rq/tune_costs.py refs                      # once: reference times and shapes -> data/lb197/refs.pkl
  data/lb192/venv/bin/python scripts/rq/tune_costs.py run --name A --params p.json [--legacy] [--half tune|held_out|all]
  data/lb192/venv/bin/python scripts/rq/tune_costs.py grid --grid grid.json --half tune
  data/lb192/venv/bin/python scripts/rq/tune_costs.py report --md results/rq/LB-197.md   # tables (between the auto markers)

`run` routes all 500 trips once with `lowbridge-route batch` (one process; `--params` goes to `--intersection-costs`, requests
carry `options.intersection_costs: true` unless `--legacy`), runs the LB-193 weird-route detectors in-process on the responses,
and writes data/lb197/<name>.json: per trip time, km, time ratio and overlap against each reference, and detector hits.
`summary` (and `run`) print per-stratum medians for one half. The split is deterministic: trips whose numeric id is even
(c002, c004, ...) are the tuning half, odd ids the held-out half.

Reference shapes are cached outside the repo (data/lb197/refs.pkl: OSRM and Valhalla geometry, never committed).

TomTom traffic-off (#196) is never cached (its terms forbid storing results): `tomtom` routes the held-out half before and
after, asks TomTom once per trip (about 250 calls, needs scripts/rq/tomtom.py from #196 and the key file) and prints only
per-stratum aggregates, which are what results/rq/LB-197.md may hold:
  data/lb192/venv/bin/python scripts/rq/tune_costs.py tomtom
"""
import argparse
import json
import pickle
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "scripts/rq"))
import compare  # noqa: E402
from tests.rq.weird_routes import DETECTORS, FileGraph, detect  # noqa: E402

OUT = ROOT / "data/lb197"
GRAPH = ROOT / "data/m5/north-carolina.graph"
ENGINE = ROOT / "engine/swift/LowbridgeEngine/.build/release/lowbridge-route"
TRIPS = ROOT / "tests/rq/trips500.json"
REFS = ("valhalla", "osrm")  # "tomtom" (traffic off) when #196 lands
STRATA = ("city", "suburban", "highway", "cross_state")


def half_of(trip_id):
    return "tune" if int(trip_id[1:]) % 2 == 0 else "held_out"


def cmd_refs(a):
    trips, truck = compare.load_trips(TRIPS)
    provs = {"valhalla": compare.valhalla_provider(a.valhalla_config, truck), "osrm": compare.osrm_provider(a.osrm_url)}
    refs = {}
    for i, t in enumerate(trips):
        refs[t["id"]] = {k: p(t) for k, p in provs.items()}
        if (i + 1) % 50 == 0:
            print(f"{i + 1}/{len(trips)}", flush=True)
    OUT.mkdir(parents=True, exist_ok=True)
    pickle.dump(refs, open(OUT / "refs.pkl", "wb"))
    print("wrote", OUT / "refs.pkl")


def route_all(trips, truck, params, legacy, engine, graph):
    with tempfile.TemporaryDirectory() as td:
        req, resp = Path(td, "r.jsonl"), Path(td, "o.jsonl")
        reqs = []
        with open(req, "w") as f:
            for t in trips:
                r = {"origin": t["origin"], "destination": t["destination"], "departure_time": compare.DEPART, "options": {"cost_model": "base"}}
                if not legacy:
                    r["options"]["intersection_costs"] = True
                if t["mode"] == "truck":
                    r["vehicle"] = truck
                reqs.append(r)
                f.write(json.dumps(r) + "\n")
        args = [str(engine), "batch", str(graph), str(req), str(resp)]
        if params:
            args += ["--intersection-costs", str(params)]
        subprocess.run(args, check=True, stdout=subprocess.DEVNULL)
        return reqs, [json.loads(line) for line in open(resp)]


def evaluate(trips, reqs, resps, refs, g):
    rows = []
    for t, req, d in zip(trips, reqs, resps):
        row = {"id": t["id"], "stratum": t["stratum"], "mode": t["mode"], "half": half_of(t["id"])}
        if d.get("status") != "ok":
            row["status"] = d.get("error", {}).get("code", "error")
            rows.append(row)
            continue
        r = d["route"]
        row.update(status="ok", time_s=r["duration_s"], km=r["distance_m"] / 1000,
                   hits=sorted({h.detector for h in detect(r, req, g)}))
        line = [tuple(c) for c in r["geometry"]["coordinates"]]
        for name in REFS:
            ref = (refs.get(t["id"]) or {}).get(name)
            if ref:
                row[f"{name}_time_ratio"] = r["duration_s"] / ref["time_s"]
                row[f"{name}_overlap"] = compare.overlap(line, ref["line"])
        rows.append(row)
    return rows


def summarize(rows, half):
    sel = [r for r in rows if r.get("status") == "ok" and (half == "all" or r["half"] == half)]
    out = {"half": half, "n": len(sel), "strata": {}}
    for mode in ("car", "truck"):
        for st in STRATA + ("all",):
            s = [r for r in sel if r["mode"] == mode and (st == "all" or r["stratum"] == st)]
            if not s:
                continue
            e = {"n": len(s)}
            for name in REFS:
                tr = [r[f"{name}_time_ratio"] for r in s if f"{name}_time_ratio" in r]
                ov = [r[f"{name}_overlap"] for r in s if f"{name}_overlap" in r]
                if tr:
                    e[f"{name}_time_ratio"] = [float(np.percentile(tr, p)) for p in (10, 50, 90)]
                    e[f"{name}_within10"] = sum(abs(x - 1) <= 0.10 for x in tr) / len(tr)
                if ov:
                    e[f"{name}_overlap_median"] = float(np.median(ov))
            e["share80_any"] = sum(any(r.get(f"{n}_overlap", 0) >= 0.8 for n in REFS) for r in s) / len(s)
            e["hits"] = {d: sum(d in r["hits"] for r in s) for d in DETECTORS}
            e["weird_trips"] = sum(bool(r["hits"]) for r in s)
            out["strata"][f"{mode}/{st}"] = e
    return out


def show(summary):
    print(f"half={summary['half']} n={summary['n']}")
    print(f"{'stratum':22} {'n':>4} {'valhalla p10/p50/p90':>22} {'w10%':>5} {'ovV':>5} {'ovO':>5} {'>=80%':>6} {'weird':>5}  hits")
    for k, e in summary["strata"].items():
        v = e.get("valhalla_time_ratio", [float("nan")] * 3)
        print(f"{k:22} {e['n']:>4} {v[0]:6.3f} {v[1]:6.3f} {v[2]:6.3f}   {e.get('valhalla_within10', 0):5.2f} {e.get('valhalla_overlap_median', 0):5.2f} "
              f"{e.get('osrm_overlap_median', 0):5.2f} {e['share80_any']:6.3f} {e['weird_trips']:>5}  "
              + " ".join(f"{d}={n}" for d, n in e["hits"].items() if n))


def run_one(name, params, legacy, a, refs, g, trips, truck):
    reqs, resps = route_all(trips, truck, params, legacy, a.engine, a.graph)
    rows = evaluate(trips, reqs, resps, refs, g)
    res = {"name": name, "params": json.loads(Path(params).read_text()) if params else None, "legacy": legacy, "rows": rows,
           "summary": {h: summarize(rows, h) for h in ("tune", "held_out", "all")}}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / f"{name}.json").write_text(json.dumps(res, indent=1))
    return res


def fmt_ratio(v):
    return f"{v[1]:.2f} ({v[0]:.2f} to {v[2]:.2f})"


def report(before, after, md_path):
    """Markdown tables: per stratum before / after on the held-out half (and all 500), detector hits per detector."""
    B, A = (json.loads((OUT / f"{n}.json").read_text()) for n in (before, after))
    keys = [f"car/{s}" for s in STRATA] + ["car/all", "truck/all"]
    lines = []
    for half, title in (("held_out", "Held-out half (odd ids, 250 trips): the result"), ("tune", "Tuning half (even ids, 250 trips)"),
                        ("all", "All 500 trips")):
        b, a = B["summary"][half]["strata"], A["summary"][half]["strata"]
        lines += [f"### {title}", "",
                  "Median (p10 to p90) of Lowbridge time / reference time; within 10%: share of trips whose ratio is 0.90 to 1.10; "
                  "overlap: median share of the Lowbridge route's length within 15 m of the reference; >=80%: trips sharing at least "
                  "80% of their length with Valhalla or OSRM. Before = `cost_model: base` without, after = with `intersection_costs`.", "",
                  "| Stratum | n | Valhalla time ratio before | after | within 10% before | after | Valhalla overlap before | after "
                  "| OSRM overlap before | after | >=80% before | after | weird trips before | after |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for k in keys:
            if k not in b:
                continue
            x, y = b[k], a[k]
            lines.append(f"| {k} | {x['n']} | {fmt_ratio(x['valhalla_time_ratio'])} | {fmt_ratio(y['valhalla_time_ratio'])} "
                         f"| {x['valhalla_within10']:.0%} | {y['valhalla_within10']:.0%} | {x['valhalla_overlap_median']:.0%} | {y['valhalla_overlap_median']:.0%} "
                         f"| {x['osrm_overlap_median']:.0%} | {y['osrm_overlap_median']:.0%} | {x['share80_any']:.0%} | {y['share80_any']:.0%} "
                         f"| {x['weird_trips']} | {y['weird_trips']} |")
        cb, ca = b["car/all"], a["car/all"]
        lines += [""]
        if half == "held_out":
            n_all = sum(b[k]["n"] for k in ("car/all", "truck/all"))
            s80b = sum(b[k]["share80_any"] * b[k]["n"] for k in ("car/all", "truck/all")) / n_all
            s80a = sum(a[k]["share80_any"] * a[k]["n"] for k in ("car/all", "truck/all")) / n_all
            lines += ["| TomTom traffic-off (#196) | 250 | **pending** | **pending** | | | | | | | | | | |", "",
                      "TomTom row: not yet run. The plan is one run of `tune_costs.py tomtom` over this half (about 250 calls, "
                      "aggregates only, per TomTom's terms); see Findings.", ""]
            lines += [f"Pass-bar view (held-out): car median time ratio to Valhalla {cb['valhalla_time_ratio'][1]:.3f} -> "
                      f"{ca['valhalla_time_ratio'][1]:.3f}; trips sharing >=80% with a reference {s80b:.1%} -> {s80a:.1%} (bar 90%).", ""]
    lines += ["### Weird-route detector hits (trips with a hit), all 500 trips", "",
              "| Stratum | " + " | ".join(f"{d} before | after" for d in DETECTORS) + " |",
              "|---|" + "---|---|" * len(DETECTORS)]
    for k in keys:
        b, a = B["summary"]["all"]["strata"].get(k), A["summary"]["all"]["strata"].get(k)
        if b:
            lines.append(f"| {k} | " + " | ".join(f"{b['hits'][d]} | {a['hits'][d]}" for d in DETECTORS) + " |")
    tb = sum(B["summary"]["all"]["strata"][k]["weird_trips"] for k in ("car/all", "truck/all"))
    ta = sum(A["summary"]["all"]["strata"][k]["weird_trips"] for k in ("car/all", "truck/all"))
    lines += ["", f"Weird trips (any detector), all 500: {tb} -> {ta}.", ""]
    text = "\n".join(lines)
    if md_path:
        p = Path(md_path)
        s = p.read_text()
        a0, a1 = s.index("<!-- auto:start -->") + len("<!-- auto:start -->"), s.index("<!-- auto:end -->")
        p.write_text(s[:a0] + "\n\n" + text + "\n" + s[a1:])
    else:
        print(text)


def cmd_tomtom():
    import tomtom  # scripts/rq/tomtom.py (#196)
    trips, truck = compare.load_trips(TRIPS)
    held = [t for t in trips if half_of(t["id"]) == "held_out"]
    routes = {}
    for name, legacy in (("before", True), ("after", False)):
        _, resps = route_all(held, truck, None, legacy, ENGINE, GRAPH)
        routes[name] = [d["route"] if d.get("status") == "ok" else None for d in resps]
    client = tomtom.TomTomClient(tomtom.read_key(), max_calls=300)
    prov = tomtom.tomtom_provider(client, truck_profile=truck)
    rows = []  # memory only
    for i, t in enumerate(held):
        try:
            ref = prov(t)
        except tomtom.TomTomError:
            ref = None
        if not ref:
            continue
        row = {"stratum": t["stratum"], "mode": t["mode"]}
        for name in ("before", "after"):
            r = routes[name][i]
            if r:
                row[name + "_ratio"] = r["duration_s"] / ref["time_s"]
                row[name + "_overlap"] = compare.overlap([tuple(c) for c in r["geometry"]["coordinates"]], ref["line"])
        rows.append(row)
    out = {"calls": client.calls, "trips": len(rows), "strata": {}}
    for mode in ("car", "truck"):
        for st in STRATA + ("all",):
            s = [r for r in rows if r["mode"] == mode and (st == "all" or r["stratum"] == st)]
            if s:
                out["strata"][f"{mode}/{st}"] = {"n": len(s), **{name: {
                    "ratio_p10_p50_p90": [round(float(np.percentile([r[name + "_ratio"] for r in s], p)), 3) for p in (10, 50, 90)],
                    "within10": round(sum(abs(r[name + "_ratio"] - 1) <= 0.1 for r in s) / len(s), 3),
                    "share80": round(sum(r[name + "_overlap"] >= 0.8 for r in s) / len(s), 3)} for name in ("before", "after")}}
    print(json.dumps(out, indent=1))  # aggregates only


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["refs", "run", "grid", "summary", "report", "tomtom"])
    ap.add_argument("--before", default="legacy")
    ap.add_argument("--after", default="final")
    ap.add_argument("--md", help="write the report tables into this markdown file between its auto markers")
    ap.add_argument("--name")
    ap.add_argument("--params")
    ap.add_argument("--legacy", action="store_true", help="no intersection costs (the base model before LB-197)")
    ap.add_argument("--half", default="tune", choices=["tune", "held_out", "all"])
    ap.add_argument("--grid", help="JSON list of {name, params} (params: dict)")
    ap.add_argument("--engine", default=str(ENGINE))
    ap.add_argument("--graph", default=str(GRAPH))
    ap.add_argument("--osrm-url", default="http://127.0.0.1:5101")
    ap.add_argument("--valhalla-config", default=str(ROOT / "data/lb192/valhalla/valhalla.json"))
    a = ap.parse_args()
    if a.cmd == "refs":
        return cmd_refs(a)
    if a.cmd == "tomtom":
        return cmd_tomtom()
    if a.cmd == "report":
        return report(a.before, a.after, a.md)
    if a.cmd == "summary":
        show(json.loads((OUT / f"{a.name}.json").read_text())["summary"][a.half])
        return
    refs = pickle.load(open(OUT / "refs.pkl", "rb"))
    g = FileGraph(a.graph)
    g.bans_from(0)
    trips, truck = compare.load_trips(TRIPS)
    if a.cmd == "run":
        show(run_one(a.name, a.params, a.legacy, a, refs, g, trips, truck)["summary"][a.half])
    else:
        for c in json.loads(Path(a.grid).read_text()):
            p = OUT / f"params_{c['name']}.json"
            p.write_text(json.dumps(c["params"]))
            print("==", c["name"], json.dumps(c["params"]))
            show(run_one(c["name"], str(p), False, a, refs, g, trips, truck)["summary"][a.half])


if __name__ == "__main__":
    main()
