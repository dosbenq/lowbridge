#!/usr/bin/env python3
"""PL-2 held-out sketches: 8 more sketches from the PL-3 road-tracing generator, other waypoints and other seeds
(5000+i instead of 1000+i), never used to choose snapper parameters.

Usage (repo root; the generator is scripts/pl3/make_sketches.py from the PL-3 follow-up branch, pass its path):
    uv run scripts/pl2/make_heldout.py --generator PATH/make_sketches.py --out results/pl2/heldout/sketches [--graph G] [--bin B]
"""
import argparse, importlib.util, json
from pathlib import Path

FAY = (35.0527, -78.8784); GVL = (35.6127, -77.3664); HIC = (35.7332, -81.3412); RMT = (35.9382, -77.7905)
BUR = (36.0957, -79.4378); LUM = (34.6182, -79.0089)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--generator", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--graph"); ap.add_argument("--bin")
    a = ap.parse_args()
    spec = importlib.util.spec_from_file_location("make_sketches", a.generator)
    M = importlib.util.module_from_spec(spec); spec.loader.exec_module(M)
    S = [("h1-fay-ral", [("pt", FAY), ("pt", M.RAL)]),
         ("h2-gvl-rmt-ral-spur", [("pt", GVL), ("pt", RMT), ("pt", M.RAL), ("spur", 0, 2500)]),
         ("h3-hic-clt-sal-loop", [("pt", HIC), ("pt", M.CLT), ("loop", 1200), ("pt", M.SAL)]),
         ("h4-bur-gso-wsm", [("pt", BUR), ("pt", M.GSO), ("pt", M.WSM)]),
         ("h5-lum-fay-gol", [("pt", LUM), ("pt", FAY), ("pt", M.GOL)]),
         ("h6-avl-hic", [("pt", M.AVL), ("pt", M.MAR), ("pt", HIC)]),
         ("h7-ilm-lum-spur", [("pt", M.ILM), ("pt", LUM), ("spur", 90, 4000)]),
         ("h8-dur-rmt-gvl", [("pt", M.DUR), ("pt", RMT), ("pt", GVL), ("spur", 180, 3000)])]
    kw = {k: v for k, v in (("graph", a.graph), ("binary", a.bin)) if v}
    out = Path(a.out); out.mkdir(parents=True, exist_ok=True)
    for i, (name, ops) in enumerate(S, start=101):
        doc, trace, far = M.make(i, name, ops, seed_base=5000 - 100, **kw)
        (out / f"{name}.json").write_text(json.dumps(doc, indent=0) + "\n")
        print(name, len(doc["points"]), "points, max", round(far), "m from road trace")

if __name__ == "__main__":
    main()
