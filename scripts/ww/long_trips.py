#!/usr/bin/env python3
"""Compares long trips routed from cells with the same trips on a whole graph (results/nav/NAV-1.md).

  python3 scripts/ww/long_trips.py <reference dir> <cells dir> [out.csv]

Both folders are written by `lowbridge-cells trips`. Same = travel time, distance, every point of the line, every instruction with its distance
and lanes, and every warning.
"""
import csv
import json
import sys
from pathlib import Path


def say(r):
    return ([(m["type"], m.get("modifier"), m["instruction"], m["distance_m"], len((m.get("lane_guidance") or {}).get("lanes", []))) for m in r["maneuvers"]],
            [(w["code"], w["message"]) for w in r["warnings"]])


ref, got = Path(sys.argv[1]), Path(sys.argv[2])
rows = []
for f in sorted(got.glob("*.stats.json")):
    st = json.loads(f.read_text())
    a, b = (json.loads((d / f"{st['id']}.json").read_text()) for d in (ref, got))
    x, y = a.get("route"), b.get("route")
    if not x or not y:
        what = "same error" if (a.get("error") or {}).get("code") == (b.get("error") or {}).get("code") else "status differs"
    elif x["geometry"] == y["geometry"]:
        what = "same" if (x["duration_s"], x["distance_m"]) == (y["duration_s"], y["distance_m"]) and say(x) == say(y) else "same line, different time or guidance"
    else:
        d = y["duration_s"] - x["duration_s"]
        what = "tie" if abs(d) < 1e-3 else "cells slower" if d > 0 else "cells faster"
    rows.append({"id": st["id"], "result": what, "ref_s": x and x["duration_s"], "cells_s": y and y["duration_s"], "ref_km": x and x["distance_m"] / 1000,
                 "cells_km": y and y["distance_m"] / 1000, **{k: st[k] for k in st if k not in ("id", "status")}})
    r = rows[-1]
    print(f"{r['id']:28} {what:38} {(r['cells_s'] or 0) - (r['ref_s'] or 0):+9.1f} s of {(r['ref_s'] or 0) / 3600:5.1f} h  {r['cells_km'] or 0:7.0f} km  {r['peak_mb']:5.0f} MB  "
          f"{r['fetched_mb']:5.0f} MB read  {r['rounds']} rounds  {r['cpu_s']:5.1f} s cpu")
print(sum(r["result"] == "same" for r in rows), "of", len(rows), "the same; largest peak", round(max(r["peak_mb"] for r in rows)), "MB")
if len(sys.argv) > 3:
    with open(sys.argv[3], "w", newline="") as f:
        w = csv.DictWriter(f, rows[0].keys())
        w.writeheader()
        w.writerows({k: round(v, 3) if isinstance(v, float) else v for k, v in r.items()} for r in rows)
