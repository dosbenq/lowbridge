"""NAV-3: measure our arrival times against TomTom's, without writing anything of TomTom's to disk.

TomTom's terms (clause 11.4, as read by the owner) forbid storing results, so one process asks once per trip, keeps the answers in its own
memory, and compares as many versions of our own routes as asked with them. Only aggregates over at least MIN_N trips leave the process.
TomTom is the yardstick only: no shipped number is computed from its answers (those come from scripts/nav3/typical_speeds.py).

  uv run python scripts/nav3/yardstick.py serve us_tune [--max-calls 480]           # fetch, then wait for work in data/nav3/yard/us_tune/
  uv run python scripts/nav3/yardstick.py ask us_tune <name> <ours.jsonl> [...]     # aggregates of our routes -> stdout
  uv run python scripts/nav3/yardstick.py stop us_tune                              # forget the answers
"""
import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "scripts/rq"), str(ROOT / "scripts/nav3")]
import runset  # noqa: E402
import tomtom  # noqa: E402

YARD = ROOT / "data/nav3/yard"
MIN_N = 8


def overlap(ours, ref, tol=15.0):
    """Share of our route's length within `tol` m of the reference line (points every 25 m of ours against segments of theirs)."""
    from scipy.spatial import cKDTree
    k = np.array([111320 * np.cos(np.radians(ours[0][1])), 110574])
    def dense(line, step):
        p = np.asarray(line, float) * k
        d = np.hypot(*np.diff(p, axis=0).T)
        s = np.concatenate([[0], np.cumsum(d)])
        q = np.arange(0, s[-1] + step, step).clip(max=s[-1])
        return np.column_stack([np.interp(q, s, p[:, 0]), np.interp(q, s, p[:, 1])])
    return float((cKDTree(dense(ref, 5)).query(dense(ours, 25))[0] <= tol).mean())


def summary(rows):
    x = np.array([r["ratio"] for r in rows])
    f = np.array([r["ratio_free"] for r in rows])
    return {"n": len(rows), "p10_p50_p90": [round(float(v), 3) for v in np.percentile(x, (10, 50, 90))], "median_abs_err": round(float(np.median(abs(x - 1))), 3),
            "within10": round(float((abs(x - 1) <= .1).mean()), 3), "within20": round(float((abs(x - 1) <= .2).mean()), 3),
            "median_vs_traffic_off": round(float(np.median(f)), 3), "same_road_80": round(float(np.mean([r["overlap"] >= .8 for r in rows])), 3)}


def aggregate(trips, answers, ours):
    rows = []
    for t in trips:
        a, o = answers.get(t["id"]), ours.get(t["id"])
        if a and o and "s" in o:
            km = o["km"]
            rows.append({**t, "ratio": o["s"] / a["typical"], "ratio_free": o["s"] / a["free"], "overlap": overlap(o["line"], a["line"]), "km": km,
                         "length": "0-5 km" if km < 5 else "5-15 km" if km < 15 else "15-40 km" if km < 40 else "40-120 km" if km < 120 else "over 120 km",
                         "mostly": mostly(o["trace"]) if o.get("trace") else "not known"})
    out = {"trips": len(trips), "compared": len(rows), "groups": {}}
    def put(k, sel):
        if len(sel) >= MIN_N:
            out["groups"][k] = summary(sel)
    mid = [r for r in rows if r["band"] == "midday"]
    put("midday / all", mid)
    for key in ("stratum", "length", "mostly", "place"):
        for v in sorted({r[key] for r in mid}):
            put(f"midday / {key} / {v}", [r for r in mid if r[key] == v])
            if key == "mostly":  # the speed question alone: trips where both routers drive the same roads
                put(f"midday / same roads, {v}", [r for r in mid if r[key] == v and r["overlap"] >= .9])
    peak = {r["id"].split("@")[0] for r in rows if "@" in r["id"]}
    put("peak trips / midday", [r for r in mid if r["id"] in peak])
    for b in ("am", "pm"):
        put(f"peak trips / {b}", [r for r in rows if r["band"] == b])
    return out


def mostly(trace):
    """The kind of road most of our time is on: by class, urban (10 or more junctions per km2) or rural."""
    names = ["freeway", "trunk", "primary", "secondary", "tertiary"] + ["local"] * 6
    t = {}
    for e in trace:
        k = names[min(e[0], 10)] + (" urban" if e[4] >= 10 else " rural")
        t[k] = t.get(k, 0) + e[7] * e[5]
    k = max(t, key=t.get)
    return k if t[k] >= .5 * sum(t.values()) else "mixed"


def serve(name, max_calls):
    d = YARD / name
    d.mkdir(parents=True, exist_ok=True)
    for f in d.iterdir():
        f.unlink()
    trips, answers = runset.runset(name), {}
    c = tomtom.TomTomClient(tomtom.read_key(), max_calls=max_calls)
    stop, bad = False, 0
    for i, t in enumerate(trips):
        try:
            r = c.route((t["origin"]["lat"], t["origin"]["lon"]), (t["destination"]["lat"], t["destination"]["lon"]), traffic=False, depart_at=t["depart"],
                        truck=t.get("truck"))
        except tomtom.BudgetExhausted:
            stop = True
            break
        except tomtom.TomTomError:
            r = None
        if r and r["historic_s"]:
            answers[t["id"]] = {"typical": r["historic_s"], "free": r["no_traffic_s"] or r["time_s"], "line": r["line"]}
        else:
            bad += 1
        time.sleep(.25)
        (d / "state.json").write_text(json.dumps({"done": i + 1, "of": len(trips), "calls": c.calls, "no_answer": bad, "ready": False}))
        if i == 7 and bad > 4:  # something is wrong with the request: do not burn the budget
            break
    (d / "state.json").write_text(json.dumps({"answers": len(answers), "of": len(trips), "calls": c.calls, "retries": c.retries, "no_answer": bad, "budget_hit": stop, "ready": True}))
    while not (d / "stop").exists():
        for q in d.glob("*.ask"):
            try:
                ours = {}
                for p in json.loads(q.read_text()):
                    for line in open(p):
                        r = json.loads(line)
                        ours[r["id"]] = r
                res = aggregate(trips, answers, ours)
            except Exception as e:  # keep the answers: a bad input must not end the process
                res = {"error": type(e).__name__ + ": " + str(e)[:200]}
            q.with_suffix(".tmp").write_text(json.dumps(res, indent=1))
            q.unlink()
            q.with_suffix(".tmp").rename(q.with_suffix(".json"))
        time.sleep(1)


def table(res):
    print(f"{res['compared']} of {res['trips']} trips compared")
    print(f"{'':46}   n    p10   p50   p90  med|e| <=10% <=20%  vs free  same road")
    for k, g in res["groups"].items():
        a, b, c = g["p10_p50_p90"]
        print(f"{k:46} {g['n']:3d}  {a:.2f}  {b:.2f}  {c:.2f}  {g['median_abs_err']:.3f}  {g['within10']:4.0%}  {g['within20']:4.0%}   {g['median_vs_traffic_off']:.2f}     {g['same_road_80']:4.0%}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["serve", "ask", "stop"])
    ap.add_argument("set")
    ap.add_argument("name", nargs="?")
    ap.add_argument("ours", nargs="*")
    ap.add_argument("--max-calls", type=int, default=100)
    a = ap.parse_args()
    if a.cmd == "serve":
        serve(a.set, a.max_calls)
    elif a.cmd == "stop":
        (YARD / a.set / "stop").touch()
    else:
        q = YARD / a.set / f"{a.name}.ask"
        q.with_suffix(".json").unlink(missing_ok=True)
        q.with_suffix(".new").write_text(json.dumps([str(Path(p).resolve()) for p in a.ours]))
        q.with_suffix(".new").rename(q)
        while not q.with_suffix(".json").exists():
            time.sleep(.5)
        res = json.loads(q.with_suffix(".json").read_text())
        table(res) if "groups" in res else print(res)
