"""Summarise a route-quality sweep (scripts/night/sweep.sh): per-stratum medians/p10/p90 of the time ratio and overlap, the share of
trips with >= 80% overlap, weird-route detector hit counts and the 50 worst trips, per cost mode. Standard library only.

  python3 scripts/night/sweep_summary.py data/night/sweep [mode ...]      (default modes: default intersections)
Reads <dir>/compare_<mode>.csv and <dir>/weird_<mode>.json; writes <dir>/summary.md.
"""
import csv
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path

REFS = ("osrm", "valhalla")
STRATA = ("city", "suburban", "highway", "cross_state")
LABEL = {"default": "current main default (intersection_costs off)", "intersections": "intersection_costs on (story/LB-198 default)"}


def q(v, p):
    v = sorted(x for x in v if x is not None and not math.isnan(x))
    if not v:
        return None
    k = (len(v) - 1) * p
    lo, hi = math.floor(k), math.ceil(k)
    return v[lo] + (v[hi] - v[lo]) * (k - lo)


def f(x, d=3):
    return "-" if x is None else f"{x:.{d}f}"


def num(r, k):
    try:
        return float(r[k])
    except (KeyError, ValueError):
        return None


def load(d, mode):
    p = Path(d, f"compare_{mode}.csv")
    return list(csv.DictReader(open(p))) if p.exists() else None


def section(d, mode):
    out = [f"## Mode: {LABEL.get(mode, mode)}", ""]
    rows = load(d, mode)
    if rows is None:
        return out + [f"compare_{mode}.csv is missing (the run did not finish; see {mode}.log).", ""]
    ok = [r for r in rows if r["lb_time_s"]]
    out += [f"{len(rows)} trips, {len(ok)} routed by Lowbridge, {len(rows) - len(ok)} without a route.", ""]
    for ref in REFS:
        out += [f"### vs {ref.upper()}", "",
                "| stratum | n | time ratio p10 | median | p90 | dist ratio median | overlap p10 | overlap median | overlap >= 80% |",
                "|---|---|---|---|---|---|---|---|---|"]
        groups = defaultdict(list)
        for r in ok:
            if r.get(f"{ref}_time_ratio"):
                groups[(r["stratum"], r["mode"])].append(r)
                groups[("ALL", r["mode"])].append(r)
                groups[("ALL", "all")].append(r)
        keys = [(s, m) for s in STRATA + ("ALL",) for m in ("car", "truck", "all") if (s, m) in groups]
        for s, m in keys:
            g = groups[(s, m)]
            tr = [num(r, f"{ref}_time_ratio") for r in g]
            ov = [num(r, f"{ref}_overlap") for r in g]
            share = sum(1 for x in ov if x is not None and x >= 0.8) / len(g)
            out.append(f"| {s}/{m} | {len(g)} | {f(q(tr, .1))} | {f(q(tr, .5))} | {f(q(tr, .9))} | "
                       f"{f(q([num(r, f'{ref}_dist_ratio') for r in g], .5))} | {f(q(ov, .1))} | {f(q(ov, .5))} | {share:.1%} |")
        out.append("")
    # trips sharing >= 80% with at least one reference (the plan's pass bar: 90% of trips)
    best = [max(num(r, f"{x}_overlap") or 0 for x in REFS) for r in ok]
    out += [f"Trips with overlap >= 80% against at least one reference: {sum(b >= .8 for b in best) / max(len(best), 1):.1%}; "
            f"against both: {sum(min(num(r, f'{x}_overlap') or 0 for x in REFS) >= .8 for r in ok) / max(len(ok), 1):.1%}.", ""]
    w = Path(d, f"weird_{mode}.json")
    weird = {}
    if w.exists():
        j = json.load(open(w))
        out += [f"### Weird-route detectors ({j['trips']} trips, {j['routed']} routed)", "",
                "| detector | trips with a hit |", "|---|---|"]
        for k, v in sorted(j["per_detector"].items()):
            out.append(f"| {k} | {v} |")
        n_weird = sum(1 for r in j["results"] if r["hits"])
        out += [f"| any detector | {n_weird} |", ""]
        weird = {r["name"].split()[0]: sorted({h["detector"] for h in r["hits"]}) for r in j["results"] if r["hits"]}
    else:
        out += [f"weird_{mode}.json is missing (the detector run did not finish).", ""]

    def badness(r):  # low overlap with either reference, then a far-off time ratio
        ov = min(num(r, f"{x}_overlap") if num(r, f"{x}_overlap") is not None else 1 for x in REFS)
        tr = max(abs(math.log(num(r, f"{x}_time_ratio"))) for x in REFS if num(r, f"{x}_time_ratio")) if any(num(r, f"{x}_time_ratio") for x in REFS) else 0
        return (ov, -tr)
    worst = sorted(ok, key=badness)[:50]
    out += ["### Worst 50 trips (lowest overlap with either reference, then largest time-ratio deviation)", "",
            "| id | stratum | mode | km | osrm overlap | valhalla overlap | osrm t-ratio | valhalla t-ratio | weird hits |", "|---|---|---|---|---|---|---|---|---|"]
    for r in worst:
        out.append(f"| {r['id']} | {r['stratum']} | {r['mode']} | {r['lb_km']} | {r.get('osrm_overlap') or '-'} | {r.get('valhalla_overlap') or '-'} | "
                   f"{r.get('osrm_time_ratio') or '-'} | {r.get('valhalla_time_ratio') or '-'} | {','.join(weird.get(r['id'], [])) or '-'} |")
    out.append("")
    return out


def delta(d, modes):
    a, b = (load(d, m) for m in modes[:2])
    if not a or not b:
        return []
    ia = {r["id"]: r for r in a}
    out = ["## Intersection costs on vs off (same trips)", "", "| stratum | n | median lb time change | p10 | p90 | median overlap change vs OSRM |", "|---|---|---|---|---|---|"]
    g = defaultdict(list)
    for r in b:
        o = ia.get(r["id"])
        if o and o["lb_time_s"] and r["lb_time_s"]:
            g[r["stratum"]].append((float(r["lb_time_s"]) / float(o["lb_time_s"]) - 1, (num(r, "osrm_overlap") or 0) - (num(o, "osrm_overlap") or 0)))
    for s in STRATA:
        if g[s]:
            t = [x[0] for x in g[s]]
            out.append(f"| {s} | {len(t)} | {q(t, .5):+.1%} | {q(t, .1):+.1%} | {q(t, .9):+.1%} | {q([x[1] for x in g[s]], .5):+.3f} |")
    return out + [""]


def main():
    d = Path(sys.argv[1])
    modes = sys.argv[2:] or ["default", "intersections"]
    meta = json.load(open(d / "meta.json")) if (d / "meta.json").exists() else {}
    out = ["# Route-quality overnight sweep", "", "No TomTom calls. References: OSRM (car.lua, MLD) and Valhalla (auto/truck costing), no traffic, from the same NC extract; "
           "Lowbridge departs Wed 2026-12-16 10:00 -05:00. Time ratio = Lowbridge / reference (below 1: we are faster; the references drive their own speed models). "
           "Overlap = share of the Lowbridge route within 15 m of the reference route.", ""]
    out += [f"- {k}: {v}" for k, v in meta.items()] + [""]
    for m in modes:
        out += section(d, m)
    out += delta(d, modes)
    (d / "summary.md").write_text("\n".join(out))
    print("wrote", d / "summary.md")


if __name__ == "__main__":
    main()
