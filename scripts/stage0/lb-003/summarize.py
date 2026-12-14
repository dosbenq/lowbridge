"""LB-003 step 5: aggregate saved outputs into results/stage0/lb-003-bench.json.

Usage (repo root): uv run python -I scripts/stage0/lb-003/summarize.py data/lb003 results/stage0/lb-003-bench.json
"""
import csv
import json
import re
import sys

import numpy as np

# Extrapolation anchors (node counts). Sources noted in LB-003.md.
NC_PBF_BYTES = 432317623
TARGETS = {
    "US_dimacs": {"nodes": 23947347, "src": "DIMACS 9th Challenge full USA graph (TIGER/Line), 23,947,347 nodes; confirmed by architecture-performance.fr benchmark-road-networks post (23,947,347 vertices, 57,708,624 edges). Different graph definition from ours."},
    "US_pbf_ratio": {"pbf_gb": 11.5, "src": "Geofabrik us-latest.osm.pbf 11.5 GB vs NC 0.432 GB, node count scaled by file size"},
    "Europe_ptv": {"nodes": 19_000_000, "src": "PTV Europe (17 countries), ~19M nodes, per a web-search summary of the DIMACS 9th Challenge download page; direct fetch failed 2026-12-14; order-of-magnitude only. Different graph definition from ours."},
    "Europe_pbf_ratio": {"pbf_gb": 33.3, "src": "Geofabrik europe-latest.osm.pbf 33.3 GB vs NC 0.432 GB, node count scaled by file size (upper bound: Europe OSM is more detailed)"},
}


def tl(path):
    txt = open(path).read()
    real = float(re.search(r"([\d.]+) real", txt).group(1))
    rss = int(re.search(r"(\d+)\s+maximum resident set size", txt).group(1))
    fp = re.search(r"(\d+)\s+peak memory footprint", txt)
    return {"wall_s": real, "max_rss_bytes": rss, "peak_footprint_bytes": int(fp.group(1)) if fp else None}


def runs(path):
    with open(path) as f:
        r = list(csv.DictReader(f))
    q = np.array([int(x["query_ns"]) for x in r]) / 1e6
    st = np.array([int(x["settled"]) for x in r])
    return {"n_trips": len(r), "median_ms": float(np.median(q)), "p90_ms": float(np.percentile(q, 90)),
            "mean_ms": float(q.mean()), "max_ms": float(q.max()),
            "settled_median": float(np.median(st)), "settled_mean": float(st.mean()), "settled_p90": float(np.percentile(st, 90)),
            "ns_per_settled_node": float(q.sum() * 1e6 / st.sum())}


def loadline(path):
    m = re.search(r"load_s=([\d.]+)", open(path).read())
    return float(m.group(1))


def main(D, out):
    L = D + "/logs"
    g = json.load(open(D + "/graph_stats.json"))
    n, m = g["nodes"], g["edges"]
    res = {"graph": g, "graph_md5": open(L + "/graph.md5").read().strip(), "build_time_l": tl(L + "/build.time"),
           "load": {k: open(f"{L}/{f}").read() for k, f in
                    [("before", "load_before.txt"), ("mid", "load_mid.txt"), ("after", "load_after.txt")]},
           "wait_log": [re.sub(r"^(busy: [\d.]+ \d+ )(\S+).*", lambda mm: mm.group(1) + mm.group(2).split("/")[-1], ln)
                        for ln in open(L + "/wait.log").read().splitlines()]}
    rb = L + "/rebuild_md5.txt"
    try:
        res["graph_md5_rebuild_check"] = open(rb).read().strip()
    except FileNotFoundError:
        pass
    sw = {f"run{r}": runs(f"{D}/swift_run{r}.csv") | {"time_l": tl(f"{L}/swift_run{r}.time")} for r in (1, 2, 3)}
    res["swift"] = {"compile": "swiftc -O (Swift 6.4.2)", "baseline_time_l": tl(L + "/swift_base.time"),
                    "load_only_time_l": tl(L + "/swift_load.time"), "load_s": loadline(L + "/swift_load.out"),
                    "runs": sw,
                    "median_ms_across_runs": [sw[k]["median_ms"] for k in sw]}
    py = runs(D + "/python_run1.csv") | {"time_l": tl(L + "/py_run1.time")}
    res["python"] = {"impl": "pure Python + heapq (numpy only to read file, then .tolist())",
                     "baseline_time_l": tl(L + "/py_base.time"), "load_only_time_l": tl(L + "/py_load.time"),
                     "load_s": loadline(L + "/py_load.out"), "run1": py}
    res["check"] = {k: v for k, v in json.load(open(D + "/check.json")).items()}
    s1 = sw["run1"]
    res["speedup_swift_over_python_median"] = py["median_ms"] / s1["median_ms"]
    res["speedup_swift_over_python_mean"] = py["mean_ms"] / s1["mean_ms"]
    res["rss_ratio_python_over_swift"] = py["time_l"]["max_rss_bytes"] / s1["time_l"]["max_rss_bytes"]

    # extrapolation: memory ~ (24 B/node + 16 B/edge model), edges = nodes * (m/n of NC);
    # query time ~ settled nodes ~ proportional to n (uniform random pairs), at NC's ns/settled.
    model = lambda nn: 24 * nn + 16 * nn * (m / n)
    ex = {}
    for k, t in TARGETS.items():
        nn = t.get("nodes") or int(n * t["pbf_gb"] * 1e9 / NC_PBF_BYTES)
        f = nn / n
        row = {"src": t["src"], "nodes": nn, "edges_assumed": int(nn * m / n), "scale_vs_nc": f,
               "core_bytes_model": model(nn)}
        for lang, peak, base, q in [("swift", s1["time_l"]["max_rss_bytes"], res["swift"]["baseline_time_l"]["max_rss_bytes"], s1),
                                    ("python", py["time_l"]["max_rss_bytes"], res["python"]["baseline_time_l"]["max_rss_bytes"], py)]:
            row[lang] = {"rss_gb": (base + (peak - base) * model(nn) / model(n)) / 1e9,
                         "median_query_ms": q["median_ms"] * f, "mean_query_ms": q["mean_ms"] * f}
        ex[k] = row
    res["extrapolation"] = ex
    res["extrapolation_notes"] = ("Linear in node count; NC m/n ratio; ignores cache effects (larger graphs "
                                  "likely slower per settled node) and heap log factor; uniform random pairs = long trips.")
    res["nc_core_bytes_model"] = model(n)
    json.dump(res, open(out, "w"), indent=1)
    print(json.dumps({"swift_run1": s1, "python": py, "check": {k: v for k, v in res["check"].items() if k != "spot"},
                      "speedup_median": res["speedup_swift_over_python_median"],
                      "extrap": {k: {"n": v["nodes"], "sw": v["swift"], "py": v["python"]} for k, v in ex.items()}}, indent=1))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
