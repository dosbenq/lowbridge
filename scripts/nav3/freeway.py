"""NAV-3: our time on long trips under candidate tables, for scripts/nav3/yardstick.py. No routing: existing routes are re-timed from their traces.

  uv run python scripts/nav3/freeway.py <freeway_tune|freeway_check> <table.json> <out.jsonl>
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/nav3"))
import retime  # noqa: E402

D = ROOT / "data/nav3"
which, table, out = sys.argv[1:4]
ship = json.loads((D / "sub0.5.json").read_text())  # the table those routes were made with
flat = {**ship, "day_profile": {}}  # what the review runs were priced with
cand = json.loads(Path(table).read_text())
run = {t["id"]: t for t in json.loads((D / f"{which}.run.json").read_text())["trips"]}
rows = {}
trips = json.loads((ROOT / "tests/rq/trips500.json").read_text())["trips"]
resp = {t["id"]: json.loads(line).get("route") for t, line in zip(trips, open(D / "review/rs.jsonl"))}
for line in open(D / "review/fx_new.jsonl"):
    r = json.loads(line)
    i = "nc" + r["id"].split("|")[0]
    if i in run:
        q = resp[i[2:]]
        rows[i] = (r["trace"], q["duration_s"], flat, q["geometry"]["coordinates"], q["distance_m"] / 1000)
for line in open(D / ("us_tune.before.jsonl" if which == "freeway_tune" else "us_heldout.after.jsonl")):
    r = json.loads(line)
    if r["id"] in run:
        rows[r["id"]] = (r["trace"], r["s"], retime.BASE if which == "freeway_tune" else ship, r["line"], r["km"])
with open(out, "w") as f:
    for i, (tr, s, made_with, coords, km) in rows.items():
        t = run[i]
        ratio = retime.seconds(tr, cand, t["depart"], t["straight_km"]) / retime.seconds(tr, made_with, t["depart"], t["straight_km"])
        f.write(json.dumps({"id": i, "s": s * ratio, "km": km, "line": coords, "trace": tr}) + "\n")
print(which, len(rows), "of", len(run))
