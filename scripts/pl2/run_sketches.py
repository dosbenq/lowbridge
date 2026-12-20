#!/usr/bin/env python3
"""PL-2: snap sketches to roads with the Swift engine and score each route with the PL-3 scorer.

Usage (repo root; the scorer and sketches are PL-3's: this branch predates their merge, so pass their paths; use the
road-tracing sketches from branch story/PL-3-road-sketches, or results/pl2/heldout/sketches):
    uv run scripts/pl2/run_sketches.py --graph data/m3/north-carolina.graph --out data/pl2/run \
        --sketches results/pl3/sketches --scorer scripts/pl3/score_sketch.py [-- --sigma 300 ...]
Everything after `--` goes to `lowbridge-route snap` (see its header in main.swift). Writes <out>/<name>.route.json and
<out>/metrics.json, and prints a markdown table.
"""
import argparse, glob, importlib.util, json, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIN = os.path.join(ROOT, "engine/swift/LowbridgeEngine/.build/release/lowbridge-route")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--graph", default="data/m3/north-carolina.graph")
    ap.add_argument("--out", required=True)
    ap.add_argument("--sketches", required=True, help="directory of lowbridge.sketch.v1 files")
    ap.add_argument("--scorer", required=True, help="PL-3 score_sketch.py")
    ap.add_argument("--bin", default=BIN)
    ap.add_argument("extra", nargs="*", help="after --: options for `lowbridge-route snap`")
    a = ap.parse_args()
    spec = importlib.util.spec_from_file_location("score_sketch", a.scorer)
    sc = importlib.util.module_from_spec(spec); spec.loader.exec_module(sc)
    files = sorted(glob.glob(os.path.join(a.sketches, "*.json")))
    r = subprocess.run([a.bin, "snap", a.graph, a.out, *files, *a.extra], capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stderr or r.stdout)
    rows = []
    for line in r.stdout.splitlines():
        info = json.loads(line)
        name, sf = info["name"], os.path.join(a.sketches, info["name"] + ".json")
        _, sk = sc.read_sketch(sf)
        try:
            rt = sc.read_route(os.path.join(a.out, name + ".route.json"))
        except ValueError:  # no route found at any corridor width
            rows.append({"name": name, "pass": False, "no_route": True, "sketch_length_m": sc.length_m(sk), "mean_m": float("nan"),
                         "hausdorff_m": float("nan"), "detour_ratio": float("nan"), "snap_ms": info["snap_ms"], "floor_max_m": info["floor_max_m"],
                         "relax_level": -1})
            continue
        m = sc.score(sk, rt)
        rows.append({"name": name, **m, "snap_ms": info["snap_ms"], "prepare_ms": info["prepare_ms"], "load_ms": info["load_ms"],
                     "anchors": info["anchors"], "states": info["states"], "relax_level": info["relax_level"],
                     "floor_max_m": info["floor_max_m"], "floor_p95_m": info["floor_p95_m"]})
    json.dump(rows, open(os.path.join(a.out, "metrics.json"), "w"), indent=1)
    print("| sketch | sketch km | mean m | Hausdorff m | detour | snap s | relax | floor max m | result |\n|---|---|---|---|---|---|---|---|---|")
    for m in rows:
        print(f"| {m['name']} | {m['sketch_length_m']/1000:.1f} | {m['mean_m']:.0f} | {m['hausdorff_m']:.0f} | {m['detour_ratio']:.2f} | "
              f"{m['snap_ms']/1000:.1f} | {m['relax_level']} | {m['floor_max_m']:.0f} | {'PASS' if m['pass'] else 'FAIL'} |")
    print(f"\npass {sum(m['pass'] for m in rows)}/{len(rows)}")


if __name__ == "__main__":
    main()
