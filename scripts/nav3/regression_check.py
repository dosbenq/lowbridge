"""NAV-3: the 50 regression trips under the old and the new constants, checked against Valhalla (own process, from the same extract) before a re-record.

  data/lb192/venv/bin/python scripts/nav3/regression_check.py <lowbridge-route> <params before.json> <valhalla.json>   # table, and data/nav3/regression.{before,after}.jsonl
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts/rq")]
import compare  # noqa: E402

exe, params, config = sys.argv[1:4]
trips = json.loads((ROOT / "tests/regression/trips.json").read_text())
val = compare.valhalla_provider(config, None)
out = {n: open(ROOT / f"data/nav3/regression.{n}.jsonl", "w") for n in ("before", "after")}


def ours(req, extra):
    p = subprocess.run([exe, "route", str(ROOT / "tests/regression/durham.graph"), "-", *extra], input=json.dumps(req), capture_output=True, text=True)
    return json.loads(p.stdout).get("route")


print("| Trip | s before | s after | Valhalla s | km before | km after | same road as Valhalla before | after |\n|---|---|---|---|---|---|---|---|")
rows = []
for t in trips:
    r, truck = t["request"], bool(t["request"].get("vehicle"))
    b, a = ours(r, ["--intersection-costs", params]), ours(r, [])
    if not a or not b or r.get("waypoints"):
        if bool(a) != bool(b):
            print("STATUS CHANGED", t["name"])
        continue
    v = None if truck else val({**r, "mode": "car"})
    o = [compare.overlap([tuple(c) for c in x["geometry"]["coordinates"]], v["line"]) if v else None for x in (b, a)]
    f = lambda x: "" if x is None else f"{x:.0%}"  # noqa: E731
    print(f"| {t['name']} | {b['duration_s']:.0f} | {a['duration_s']:.0f} | {v['time_s']:.0f}" if v else f"| {t['name']} | {b['duration_s']:.0f} | {a['duration_s']:.0f} | ", end="")
    print(f" | {b['distance_m'] / 1000:.1f} | {a['distance_m'] / 1000:.1f} | {f(o[0])} | {f(o[1])} |")
    rows.append((truck, o, b["edge_ids"] != a["edge_ids"]))
    for n, x in (("before", b), ("after", a)):
        out[n].write(json.dumps({"id": t["name"], "s": x["duration_s"], "km": x["distance_m"] / 1000, "line": x["geometry"]["coordinates"]}) + "\n")
print(f"\n{len(rows)} routed, {sum(r[2] for r in rows)} on other roads")
