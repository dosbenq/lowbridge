"""Score search over fetched shards: every case of the search quality set, against only the shards a phone would have for it.

  uv run python -I scripts/ww/us_search_gate.py SEARCH_BENCH OUT data/searchq/eval_cases.jsonl WORK/gate.json [radius_km]

For each case the shards that touch a box of radius_km (default 25) around the user are joined into one file (search-bench opens one file)
and the case is run and judged by scripts/searchq/score_eval.py. Classes that ask for somewhere else (far away, a town, no location fix) also
get the shards within 5 km of the target, which is what an app does after its town list has resolved the place. Cases that need the same
shards share a file. OUT is the output folder of `us_search.py shards`.
"""
import importlib.util
import json
import math
import subprocess
import sys
import tempfile
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("us_search", HERE / "us_search.py")
us = importlib.util.module_from_spec(spec)
spec.loader.exec_module(us)

bench, out, cases_path, result = sys.argv[1:5]
radius = float(sys.argv[5]) if len(sys.argv) > 5 else 25
shards = {(c["z"], c["x"], c["y"]): c for c in json.loads((Path(out) / "shards.json").read_text())["shards"]}
ELSEWHERE = {"addr_far", "res_far", "poi_far", "poi_nofocus", "category_city", "town", "town_state", "town_typo"}


def touching(lat, lon, km):
    dl, dn = km / 111, km / (111 * math.cos(math.radians(lat)))
    hit = set()
    for z in range(us.MIN_ZOOM, us.MAX_ZOOM + 1):
        x0, y0 = us.tile(lat + dl, lon - dn, z)
        x1, y1 = us.tile(lat - dl, lon + dn, z)
        hit |= {(z, x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)} & shards.keys()
    return hit


groups = defaultdict(list)
for line in open(cases_path):
    c = json.loads(line)
    t, need = c["truth"], set()
    if c["focus"]:
        need |= touching(*c["focus"], radius)
    if (c["cls"] in ELSEWHERE or not c["focus"]) and "lat" in t:
        need |= touching(t["lat"], t["lon"], 5)
    groups[frozenset(need)].append(line)

total = defaultdict(lambda: defaultdict(lambda: defaultdict(int)))
work = Path(tempfile.mkdtemp(dir=Path(result).resolve().parent))
ns, mb = [], []
for i, (need, lines) in enumerate(sorted(groups.items(), key=lambda g: -len(g[1])), 1):
    sub = work / "shards"
    sub.mkdir(exist_ok=True)
    (sub / "shards").unlink(missing_ok=True)
    (sub / "shards").symlink_to((Path(out) / "shards").resolve())
    (sub / "shards.json").write_text(json.dumps({"shards": [shards[k] for k in sorted(need)]}))
    subprocess.run([sys.executable, "-I", str(HERE / "us_search.py"), "join", str(sub), str(work / "area.sqlite")], check=True, stdout=subprocess.DEVNULL)
    (work / "cases.jsonl").write_text("".join(lines))
    subprocess.run([sys.executable, "-I", str(HERE.parent / "searchq" / "score_eval.py"), bench, str(work / "area.sqlite"),
                    str(work / "cases.jsonl"), str(work / "score.json")], check=True, stdout=subprocess.DEVNULL)
    for split, classes in json.load(open(work / "score.json"))["summary"].items():
        for cls, v in classes.items():
            for k in ("n", "r1", "r5", "empty", "data", "match", "rank"):
                total[split][cls][k] += v[k]
    ns += [len(need)] * len(lines)
    mb += [sum(shards[k]["size"] for k in need) / 1e6] * len(lines)
    if i % 20 == 0 or i == len(groups):
        print(f"{i}/{len(groups)} shard sets", flush=True)

for f in work.iterdir():
    if f.name != "shards":
        f.unlink()
for f in (work / "shards").iterdir():
    f.unlink()
(work / "shards").rmdir()
work.rmdir()
ns.sort()
mb.sort()
fetched = {"radius_km": radius, "shards_median": ns[len(ns) // 2], "shards_p95": ns[int(0.95 * len(ns))],
           "xz_mb_median": round(mb[len(mb) // 2], 1), "xz_mb_p95": round(mb[int(0.95 * len(mb))], 1)}
json.dump({"summary": total, "fetched": fetched}, open(result, "w"), indent=1)
for split, classes in total.items():
    a = classes["ALL"]
    print(f"{split}: n={a['n']} r@1={100 * a['r1'] / a['n']:.1f} r@5={100 * a['r5'] / a['n']:.1f}")
print(fetched)
