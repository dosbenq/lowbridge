"""NAV-3: the trips of a measurement run: every trip at 11:00 local on a Wednesday, and a subset of the metro trips also at 7:30 and 16:30.

  uv run python scripts/nav3/runset.py us_tune data/nav3/us_tune.run.json
"""
import json
import sys
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parents[2]
DAY = (2027, 1, 13)  # a Wednesday outside school and public holidays; TomTom's typical time needs a departure in the future
TIMES = {"midday": (11, 0), "am": (7, 30), "pm": (16, 30)}
PEAK_EVERY = {"us_tune": 4, "us_heldout": 2}  # every n-th metro trip is also run at the two peaks


def depart(tz, band):
    return datetime(*DAY, *TIMES[band], tzinfo=ZoneInfo(tz)).isoformat()


def runset(name):
    if name == "nc_heldout":  # the car trips LB-197 held out (odd ids)
        d = json.loads((ROOT / "tests/rq/trips500.json").read_text())
        trips = [{**t, "tz": "America/New_York", "place": "North Carolina", "stratum": "nc_" + t["stratum"]} for t in d["trips"] if t["mode"] == "car" and int(t["id"][1:]) % 2]
        return [{**t, "band": "midday", "depart": depart(t["tz"], "midday")} for t in trips]
    if name == "nc_trucks":  # LB-192's 50 tractor-trailer trips
        d = json.loads((ROOT / "tests/rq/trips500.json").read_text())
        return [{**t, "tz": "America/New_York", "place": "North Carolina", "stratum": "truck_" + t["stratum"], "band": "midday", "truck": d["truck_profile"],
                 "depart": depart("America/New_York", "midday")} for t in d["trips"] if t["mode"] == "truck"]
    if name in ("freeway_tune", "freeway_check"):  # long car trips: NC cross-state (even ids to tune, odd to check) and the US highway trips of the set
        d, even = json.loads((ROOT / "tests/rq/trips500.json").read_text()), name == "freeway_tune"
        nc = [{**t, "id": "nc" + t["id"], "tz": "America/New_York", "place": "North Carolina", "stratum": "nc_cross_state"} for t in d["trips"]
              if t["mode"] == "car" and t["stratum"] == "cross_state" and (int(t["id"][1:]) % 2 == 0) == even]
        us = [t for t in json.loads((ROOT / f"tests/rq/{'us_tune' if even else 'us_heldout'}.json").read_text())["trips"] if t["stratum"] == "highway"]
        return [{**t, "band": "midday", "depart": depart(t["tz"], "midday")} for t in nc + us]
    if name == "regression":  # the car trips of tests/regression, for a re-record
        d = json.loads((ROOT / "tests/regression/trips.json").read_text())
        return [{**t["request"], "id": t["name"], "stratum": "regression", "place": "Durham", "tz": "America/New_York", "mode": "car", "band": "midday", "straight_km": 5,
                 "depart": depart("America/New_York", "midday")} for t in d if not t["request"].get("vehicle") and not t["request"].get("waypoints")]
    trips, out, k = json.loads((ROOT / f"tests/rq/{name}.json").read_text())["trips"], [], 0
    for t in trips:
        out.append({**t, "band": "midday", "depart": depart(t["tz"], "midday")})
        if t["stratum"].startswith("metro"):
            k += 1
            if k % PEAK_EVERY[name] == 0:
                out += [{**t, "id": f"{t['id']}@{b}", "band": b, "depart": depart(t["tz"], b)} for b in ("am", "pm")]
    return out


if __name__ == "__main__":
    trips = runset(sys.argv[1])
    Path(sys.argv[2]).write_text(json.dumps({"trips": trips}))
    print(sys.argv[1], len(trips))
