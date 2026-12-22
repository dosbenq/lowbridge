"""NAV-3: the 50 NC truck trips on the whole NC graph under the old and the new constants -> data/nav3/nc_trucks.{before,after}.jsonl

  python3 scripts/nav3/route_trucks.py <lowbridge-route> <params before.json>
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/nav3"))
import runset  # noqa: E402

trips = runset.runset("nc_trucks")
D = ROOT / "data/nav3"
(D / "trucks.req.jsonl").write_text("".join(json.dumps({"origin": t["origin"], "destination": t["destination"], "departure_time": t["depart"], "vehicle": t["truck"]}) + "\n" for t in trips))
for name, extra in (("before", ["--intersection-costs", sys.argv[2]]), ("after", [])):
    subprocess.run([sys.argv[1], "batch", str(ROOT / "data/m5/north-carolina.graph"), str(D / "trucks.req.jsonl"), str(D / "trucks.resp.jsonl"), *extra], check=True, stdout=subprocess.DEVNULL)
    with open(D / f"nc_trucks.{name}.jsonl", "w") as f:
        for t, line in zip(trips, open(D / "trucks.resp.jsonl")):
            r = json.loads(line).get("route")
            f.write(json.dumps({"id": t["id"], "s": r["duration_s"], "km": r["distance_m"] / 1000, "line": r["geometry"]["coordinates"]} if r else {"id": t["id"], "error": "no route"}) + "\n")
