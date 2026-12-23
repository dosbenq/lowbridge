"""NAV-3: our time for routes already made, under other constants, from their per-edge traces (no routing): quick to compare candidates with.
The road choice stays the old one; the final numbers come from routing again (route_set.sh).

  python3 scripts/nav3/retime.py <in.jsonl> <params.json> <out.jsonl>       # params: the format of us_typical_speeds.json
"""
import json
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NAMES = "motorway trunk primary secondary tertiary unclassified residential living_street service track".split()
BASE = {"urban_time_factor": {"tertiary": 1.15, "unclassified": 1.15, "residential": 1.25, "living_street": 1.25, "service": 1.25}, "rural_time_factor": {},
        "urban_junctions_per_km2": 25, "traffic_signals_s": 2, "day_profile": {},
        "minor_road_s_per_km": 0, "minor_road_truck_s_per_km": 0}  # the last two only steer the engine's route choice


def multipliers(p, depart, km):
    prof = p.get("day_profile") or {}
    d = datetime.fromisoformat(depart)
    v = prof.get("weekend" if d.weekday() >= 5 else "weekday")
    if not v:
        return 1, 1
    n, h0 = max(1, int(km / 70 * 4 + .999)), d.hour + d.minute / 60
    out = []
    for k in ("street", "freeway"):
        s = 0
        for i in range(n):
            x = h0 + (i + .5) / n * km / 70 - .5
            a, t = int(x // 1), x % 1
            s += v[k][a % 24] * (1 - t) + v[k][(a + 1) % 24] * t
        out.append(s / n)
    return out


def seconds(trace, p, depart, km):
    st, fw = multipliers(p, depart, km)
    ms = 0
    for i, (rc, link, tagged, kmh, dens, share, dm, w, sig, stop, turn, deg, node) in enumerate(trace):
        c = "link" if link else NAMES[rc] if rc < len(NAMES) else None
        f = p["rural_time_factor"].get(c, 1) if c else 1
        if c and dens >= p["urban_junctions_per_km2"]:
            f = max(f, p["urban_time_factor"].get(c, 1) * (fw if c in ("motorway", "trunk") else st))
        ms += w * f * share / 1000 + turn + (stop + (p["traffic_signals_s"] * 1000 if sig else 0) if share > 990 or i < len(trace) - 1 else 0)
    return ms / 1000


if __name__ == "__main__":
    p = {**BASE, **json.loads(Path(sys.argv[2]).read_text())} if sys.argv[2] != "base" else BASE
    runs = {}
    for f in ROOT.glob("data/nav3/*.run.json"):
        for t in json.loads(f.read_text())["trips"]:
            runs[t["id"] if "nc_" not in t["stratum"] else "nc:" + t["id"]] = t
    err = []
    with open(sys.argv[3], "w") as out:
        for f in sys.argv[1].split(","):
            for line in open(f):
                r = json.loads(line)
                if "trace" in r:
                    t = runs.get(r["id"]) or runs["nc:" + r["id"]]
                    s = seconds(r["trace"], p, t["depart"], t["straight_km"])
                    err.append(s / r["s"])
                    r["s"] = s
                out.write(json.dumps(r) + "\n")
    err.sort()
    print(f"{len(err)} routes, new/old time p10 {err[len(err) // 10]:.3f} p50 {err[len(err) // 2]:.3f} p90 {err[len(err) * 9 // 10]:.3f}")
