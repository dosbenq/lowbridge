"""NAV-3: route quality on the 500 NC trips (weird-route detectors, road overlap with Valhalla and OSRM) for two engine binaries or parameter files.
Reads LB-197's cached references (data/lb197/refs.pkl), writes to data/nav3/.

  data/lb192/venv/bin/python scripts/nav3/nc_quality.py run <name> [--engine <lowbridge-route>] [--params <json>]
  data/lb192/venv/bin/python scripts/nav3/nc_quality.py diff <before> <after>
"""
import argparse
import json
import pickle
import sys
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/rq"))
import tune_costs as tc  # noqa: E402

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["run", "diff"])
    ap.add_argument("names", nargs="+")
    ap.add_argument("--engine", default=str(tc.ENGINE))
    ap.add_argument("--params")
    a = ap.parse_args()
    refs_at, tc.OUT = tc.OUT / "refs.pkl", ROOT / "data/nav3"
    if a.cmd == "run":
        g = tc.FileGraph(str(tc.GRAPH))
        g.bans_from(0)
        trips, truck = tc.compare.load_trips(tc.TRIPS)
        res = tc.run_one("quality_" + a.names[0], a.params, False, SimpleNamespace(engine=a.engine, graph=str(tc.GRAPH)), pickle.load(open(refs_at, "rb")), g, trips, truck)
        tc.show(res["summary"]["all"])
    else:
        b, n = ({r["id"]: r for r in json.loads((tc.OUT / f"quality_{x}.json").read_text())["rows"]} for x in a.names)
        for i in b:
            x, y = set(b[i].get("hits", [])), set(n[i].get("hits", []))
            if x != y or b[i]["status"] != n[i]["status"]:
                print(i, b[i]["stratum"], b[i]["mode"], "gone:", sorted(x - y), "new:", sorted(y - x), b[i]["status"], n[i]["status"])
