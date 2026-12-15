"""Route regression suite (LB-057): replay tests/regression/trips.json through lowbridge-route on durham.graph
and compare each answer with the recorded one. Only the route signature and the maneuver list are compared, so
fields added to the response later (speed limits, road features, meta) never fail the suite.

  python3 tests/regression/run.py            compare; prints a diff per changed trip, exits 1 if any differ
  python3 tests/regression/run.py --record   re-record every expectation (after an intended change), then review `git diff`
  --bin <path>   lowbridge-route binary (default: the one under engine/swift/LowbridgeEngine/.build)
"""
import difflib, hashlib, json, subprocess, sys
from pathlib import Path

HERE = Path(__file__).parent
ROOT = HERE.parents[1]
GRAPH, TRIPS = HERE / "durham.graph", HERE / "trips.json"


def find_bin():
    if "--bin" in sys.argv:
        return sys.argv[sys.argv.index("--bin") + 1]
    for cfg in ("release", "debug"):
        p = ROOT / "engine/swift/LowbridgeEngine/.build" / cfg / "lowbridge-route"
        if p.exists():
            return str(p)
    sys.exit("lowbridge-route not built: cd engine/swift/LowbridgeEngine && swift build")


def signature(route):
    """12 hex chars over the polyline rounded to 1e-5 deg (~1 m); changes whenever the road sequence does."""
    pts = ";".join(f"{lon:.5f},{lat:.5f}" for lon, lat in route["geometry"]["coordinates"])
    return hashlib.sha1(pts.encode()).hexdigest()[:12]


def summarize(resp):
    if resp["status"] != "ok":
        return {"status": "error", "error": resp["error"]["code"]}
    r = resp["route"]
    return {"status": "ok", "signature": signature(r), "distance_m": round(r["distance_m"]), "duration_s": round(r["duration_s"]),
            "warnings": [w["code"] for w in r["warnings"]],
            "maneuvers": [f"{m['type']}{'/' + m.get('modifier') if m.get('modifier') else ''} | {m['instruction']} | {round(m['distance_m'])} m"
                          for m in r["maneuvers"]]}


def explain(name, old, new):
    out = [f"--- {name}"]
    if old.get("status") != new["status"] or new["status"] == "error":
        out.append(f"  status {old.get('status')}/{old.get('error', '')} -> {new['status']}/{new.get('error', '')}")
    for k, unit in (("distance_m", "m"), ("duration_s", "s")):
        if k in old and k in new and old[k] != new[k]:
            out.append(f"  {k}: {old[k]} -> {new[k]} ({new[k] - old[k]:+d} {unit})")
    if old.get("signature") != new.get("signature"):
        out.append(f"  signature: {old.get('signature')} -> {new.get('signature')} (route geometry changed)")
    if old.get("warnings") != new.get("warnings"):
        out.append(f"  warnings: {old.get('warnings')} -> {new.get('warnings')}")
    ms = list(difflib.unified_diff(old.get("maneuvers", []), new.get("maneuvers", []), "recorded", "now", lineterm="", n=1))
    out += ["  " + line for line in ms]
    return "\n".join(out)


def main():
    exe, record = find_bin(), "--record" in sys.argv
    trips = json.loads(TRIPS.read_text())
    bad = []
    for t in trips:
        p = subprocess.run([exe, "route", str(GRAPH), "-"], input=json.dumps(t["request"]), capture_output=True, text=True)
        try:
            now = summarize(json.loads(p.stdout))
        except (ValueError, KeyError) as e:
            now = {"status": "error", "error": f"engine output unusable ({e!r}, exit {p.returncode}): {p.stderr.strip()[-200:]}"}
        if record:
            t["expected"] = now
        elif now != t["expected"]:
            bad.append(explain(t["name"], t["expected"], now))
    if record:
        TRIPS.write_text("[\n" + ",\n".join(fmt(t) for t in trips) + "\n]\n")
        print(f"recorded {len(trips)} trips; review with git diff {TRIPS.relative_to(ROOT)}")
        return 0
    if bad:
        print("\n".join(bad), f"\n\n{len(bad)} of {len(trips)} trips changed. If intended: python3 tests/regression/run.py --record", sep="\n")
        return 1
    print(f"all {len(trips)} trips match")
    return 0


def fmt(t):
    """One trip per block, one maneuver per line, so a re-record diffs line by line."""
    e = dict(t["expected"])
    ms = e.pop("maneuvers", None)
    exp = json.dumps(e)
    if ms is not None:
        exp = exp[:-1] + ', "maneuvers": [\n' + ",\n".join("      " + json.dumps(m) for m in ms) + "\n    ]}"
    return f'  {{"name": {json.dumps(t["name"])}, "request": {json.dumps(t["request"])},\n   "expected": {exp}}}'


if __name__ == "__main__":
    sys.exit(main())
