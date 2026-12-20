#!/usr/bin/env python3
"""PL-2b: markdown before/after tables from run_sketches.py outputs.

Usage (repo root): python3 scripts/pl2b/summarize.py --runs data/pl2b/before data/pl2b/before2 --after data/pl2b/after data/pl2b/after2
Each run dir holds one sub-dir per sketch set (pl3, heldout, old) with metrics.json and *.route.json.
Snap time is the best (lowest) of the runs given for that side; states are deterministic.
"""
import argparse, json, os


def load(dirs, sset):
    rows = {}
    for d in dirs:
        p = os.path.join(d, sset, "metrics.json")
        if not os.path.exists(p):
            continue
        for m in json.load(open(p)):
            r = rows.setdefault(m["name"], {"runs": [], "m": m})
            r["runs"].append(m["snap_ms"])
            meta = json.load(open(os.path.join(d, sset, m["name"] + ".route.json")))["meta"]
            r["states"] = meta["states"]; r["timed_out"] = meta.get("timed_out", False)
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", nargs="+", required=True)
    ap.add_argument("--after", nargs="+", required=True)
    ap.add_argument("--sets", nargs="+", default=["pl3", "heldout", "old"])
    a = ap.parse_args()
    for sset in a.sets:
        b, f = load(a.runs, sset), load(a.after, sset)
        print(f"\n### {sset}\n")
        print("| sketch | before s | after s | speed-up | states before | states after | before | after |\n|---|---|---|---|---|---|---|---|")
        tb = ta = 0
        for n in sorted(b):
            x, y = b[n], f.get(n)
            if not y:
                continue
            tx, ty = min(x["runs"]) / 1000, min(y["runs"]) / 1000
            tb += tx; ta += ty
            def res(r):
                m = r["m"]
                if m.get("no_route"):
                    return "no route (timed out)" if r["timed_out"] else "no route"
                return f"{'PASS' if m['pass'] else 'FAIL'} (mean {m['mean_m']:.0f}, Haus {m['hausdorff_m']:.0f}, detour {m['detour_ratio']:.2f}, relax {m['relax_level']})"
            print(f"| {n} | {tx:.1f} | {ty:.1f} | {tx/ty:.1f}x | {x['states']:,} | {y['states']:,} | {res(x)} | {res(y)} |")
        print(f"| **total** | {tb:.1f} | {ta:.1f} | {tb/ta:.1f}x | | | pass {sum(1 for r in b.values() if not r['m'].get('no_route') and r['m']['pass'])}/{len(b)} | pass {sum(1 for r in f.values() if not r['m'].get('no_route') and r['m']['pass'])}/{len(f)} |")


if __name__ == "__main__":
    main()
