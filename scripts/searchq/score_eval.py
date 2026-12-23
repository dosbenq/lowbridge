"""Run and score the search quality evaluation (scripts/searchq/make_eval.py) with the real Swift ranker.

    (cd app/Search && swift build -c release --product search-bench)
    uv run python -I scripts/searchq/score_eval.py SEARCH_BENCH INDEX.search.sqlite data/searchq/eval_cases.jsonl OUT.json [split]

SEARCH_BENCH is the built binary. Each case is searched like the app searches: text, focus = the user's location, limit 6. A case
that is not in the top 5 is searched again with limit 50 and looked up in the index, to say why it failed:
  rank  the right row is in the first 50 results, but not in the first 5
  match the right row is in the index, but not in the first 50 results
  data  the index has no such row
INDEX may also be the folder of the packed US set (scripts/ww/us_search.py pack): then the search is the app's `PlaceFinder` over shards, the
times are wall times with the shards on the phone, and a miss is only told apart as rank (in the first 50) or match (not found).
OUT.json holds the per-class summary and the failing cases. split: dev, held, or all (default).

What counts as right (fixed before the first run):
  address  a result whose name starts with the house number, within 400 m of the source's point
  street   (house number in no source) a result on the right street within 1.5 km
  poi      a result within 300 m with a similar name; landmark: within 1.5 km. In the US set (truth "any_branch") also a place of exactly
           that name no farther from the user than the one drawn (for a user in another state: in the same city), as for a brand
  town     a result with that name within 10 km of the town's centre
  brand    a result with the brand's name no farther from the user than 1.15 x the nearest known branch + 300 m
  category a result of the category within 15 km of the named city's centre
"""
import difflib
import json
import math
import os
import re
import sqlite3
import struct
import subprocess
import sys
import tempfile
import unicodedata

bench, index, cases_path, out_path = sys.argv[1:5]
split = sys.argv[5] if len(sys.argv) > 5 else "all"

CAT = {   # category id -> (amenities, shops, cuisines, tourisms), as app/Search StopCategories
    "coffee": ({"cafe"}, {"coffee"}, {"coffee_shop"}, set()), "fuel": ({"fuel"}, set(), set(), set()),
    "pharmacy": ({"pharmacy"}, {"chemist"}, set(), set()), "pizza": (set(), set(), {"pizza"}, set()),
    "grocery": (set(), {"supermarket", "grocery", "greengrocer"}, set(), set()), "hotel": (set(), set(), set(), {"hotel", "motel", "guest_house"}),
    "restaurant": ({"restaurant", "fast_food", "food_court"}, set(), set(), set()), "mexican": (set(), set(), {"mexican", "tex-mex", "tacos", "taco", "burrito"}, set()),
    "bank": ({"bank"}, set(), set(), set()), "sushi": (set(), set(), {"sushi"}, set()), "parking": ({"parking"}, set(), set(), set()),
}
ABBR = {"road": "rd", "street": "st", "drive": "dr", "avenue": "ave", "av": "ave", "boulevard": "blvd", "lane": "ln", "court": "ct", "place": "pl",
        "parkway": "pkwy", "circle": "cir", "highway": "hwy", "trail": "trl", "terrace": "ter", "north": "n", "south": "s", "east": "e", "west": "w",
        "northeast": "ne", "northwest": "nw", "southeast": "se", "southwest": "sw"}


def dist(a, b, c, d):
    p = math.pi / 180
    h = math.sin((c - a) * p / 2) ** 2 + math.cos(a * p) * math.cos(c * p) * math.sin((d - b) * p / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


def words(s):
    s = unicodedata.normalize("NFKD", (s or "").casefold()).encode("ascii", "ignore").decode().replace("'", "").replace("&", " and ")
    return [w for w in re.findall(r"[a-z0-9]+", s) if w not in ("and", "the")]


def similar(a, b):
    x, y = words(a), words(b)
    if not x or not y:
        return False
    jx, jy = "".join(x), "".join(y)
    if jx == jy or (min(len(jx), len(jy)) >= 5 and (jx.startswith(jy) or jy.startswith(jx))):
        return True
    sx, sy = set(x), set(y)
    if (sx <= sy or sy <= sx) and len(sx & sy) >= min(2, len(sx | sy)):
        return True
    return difflib.SequenceMatcher(None, jx, jy).ratio() >= 0.8


def street_core(s):
    """The words that name a street: no house number, no type or direction words."""
    w = [ABBR.get(x, x) for x in words(s)]
    if len(w) > 1 and w[0].isdigit():
        w = w[1:]
    core = [x for x in w if x not in set(ABBR.values()) | {"way"}]
    return "".join(core or w)


def right(t, r, focus):
    k, m = t["kind"], dist(t["lat"], t["lon"], r["lat"], r["lon"]) if "lat" in t else 0
    if k == "address":
        num = t["addr"].split()[0]
        return m <= 400 and re.match(re.escape(num) + r"(?!\d)", r["name"]) is not None
    if k == "street":
        return m <= 1500 and r["kind"] in ("address", "street") and street_core(r["name"]) == street_core(t["street"])
    if k == "poi":
        if not similar(t["name"], r["name"]):
            return False
        if m <= 300 or not t.get("any_branch"):
            return m <= 300
        # make_us_eval.py: another place of that very name that is no farther away than the one drawn is what the user meant; for a
        # user far away, any in the same city
        same = words(t["name"]) == words(r["name"]) and r["kind"] == "poi"
        d = dist(focus[0], focus[1], t["lat"], t["lon"])
        return same and (m <= 25000 if d > 100000 else dist(focus[0], focus[1], r["lat"], r["lon"]) <= d + 300)
    if k == "landmark":
        return m <= 1500 and similar(t["name"], r["name"])
    if k == "town":
        return m <= 10000 and words(t["name"]) == words(r["name"].split(",")[0])
    if k == "brand":
        poi = r.get("poi") or [""] * 5
        named = similar(t["name"], r["name"]) or (poi[3] and similar(t["name"], poi[3]))
        return r["kind"] == "poi" and named and dist(focus[0], focus[1], r["lat"], r["lon"]) <= 1.15 * t["nearest_m"] + 300
    if k == "category":
        am, sh, cu, to = CAT[t["category"]]
        p = r.get("poi") or [""] * 5
        ok = r.get("category") == t["category"] or p[0] in am or p[1] in sh or p[4] in to or bool(set(p[2].split(";")) & cu)
        return ok and m <= 15000
    raise ValueError(k)


def run(cases, limit):
    with tempfile.NamedTemporaryFile("w", suffix=".jsonl") as i, tempfile.NamedTemporaryFile("r", suffix=".jsonl") as o:
        for c in cases:
            i.write(json.dumps({"id": c["id"], "q": c["q"], "focus": c["focus"]}) + "\n")
        i.flush()
        subprocess.run([bench, index, "--eval", i.name, o.name, str(limit)], check=True)
        return {x["id"]: x for x in map(json.loads, open(o.name))}


packed = os.path.isdir(index)
db = sqlite3.connect(":memory:" if packed else f"file:{index}?mode=ro", uri=True)
tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master")}
if not packed:
    db.execute("PRAGMA temp_store=MEMORY")
    db.execute("CREATE TEMP TABLE near AS SELECT id, lat_e7, lon_e7 FROM place")
    db.execute("CREATE INDEX temp.near_lat ON near(lat_e7)")


def rows_near(lat, lon, m):
    dl, dn = m / 111000, m / (111000 * math.cos(math.radians(lat)))
    q = """SELECT p.kind, p.name, p.lat_e7 / 1e7, p.lon_e7 / 1e7, coalesce(t.amenity, ''), coalesce(t.shop, ''), coalesce(t.cuisine, ''),
        coalesce(t.brand, ''), coalesce(t.tourism, '') FROM near n JOIN place p ON p.id = n.id LEFT JOIN poi_tag t ON t.id = p.id
        WHERE n.lat_e7 BETWEEN ? AND ? AND n.lon_e7 BETWEEN ? AND ?"""
    for k, name, la, lo, *tags in db.execute(q, ((lat - dl) * 1e7, (lat + dl) * 1e7, (lon - dn) * 1e7, (lon + dn) * 1e7)):
        yield {"kind": ("address", "street", "place", "poi")[k], "name": name, "lat": la, "lon": lo, "poi": tags}


def has_address_point(t):
    """search.md v1.4: the house number may be in the packed address points instead of the place table."""
    if "addr_street" not in tables:
        return False
    num = t["addr"].split()[0]
    if not num.isdigit():
        return False
    dl = 0.02
    for blob, lat0, lon0 in db.execute("SELECT points, lat_e5, lon_e5 FROM addr_street WHERE lat_e5 BETWEEN ? AND ? AND lon_e5 BETWEEN ? AND ?",
                                       ((t["lat"] - dl * 8) * 1e5, (t["lat"] + dl) * 1e5, (t["lon"] - dl * 8) * 1e5, (t["lon"] + dl) * 1e5)):
        vals, x, s = [], 0, 0
        for b in blob:
            x |= (b & 0x7F) << s
            if b & 0x80:
                s += 7
            else:
                vals.append(x)
                x, s = 0, 0
        n = 0
        for j in range(0, len(vals), 3):
            n += vals[j]
            if str(n) == num and dist(t["lat"], t["lon"], (lat0 + vals[j + 1]) / 1e5, (lon0 + vals[j + 2]) / 1e5) <= 400:
                return True
    return False


def in_index(c):
    if packed:
        return True
    t = c["truth"]
    k = t["kind"]
    if k == "brand":
        f = c["focus"]
        cand = rows_near(f[0], f[1], 1.15 * t["nearest_m"] + 300)
    else:
        cand = rows_near(t["lat"], t["lon"], {"address": 400, "street": 1500, "poi": 300, "landmark": 1500, "town": 10000, "category": 15000}[k])
    if any(right(t, r, c["focus"]) for r in cand):
        return True
    return k == "address" and has_address_point(t)


cases = [c for c in map(json.loads, open(cases_path)) if split == "all" or c["split"] == split]
res = run(cases, 6)
again = []
for c in cases:
    rs = res[c["id"]]["results"]
    c["hit1"] = bool(rs) and right(c["truth"], rs[0], c["focus"])
    c["hit5"] = any(right(c["truth"], r, c["focus"]) for r in rs[:5])
    c["ms"] = res[c["id"]]["ms"]
    c["bytes"], c["first_ms"] = res[c["id"]].get("bytes"), res[c["id"]].get("first_ms")
    c["empty"] = not rs
    c["top"] = [f'{r["name"]} | {r["context"]} | {r["kind"]}' for r in rs[:5]]
    if res[c["id"]].get("error"):
        c["error"] = res[c["id"]]["error"]
    if not c["hit5"]:
        again.append(c)
deep = run(again, 50) if again else {}
for c in again:
    if any(right(c["truth"], r, c["focus"]) for r in deep[c["id"]]["results"]):
        c["why"] = "rank"
    else:
        c["why"] = "match" if in_index(c) else "data"


def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p * len(v)))] if v else 0


summary = {}
for s in ("dev", "held"):
    for cls in dict.fromkeys(c["cls"] for c in cases):
        g = [c for c in cases if c["cls"] == cls and c["split"] == s]
        if not g:
            continue
        summary.setdefault(s, {})[cls] = {
            "n": len(g), "r1": sum(c["hit1"] for c in g), "r5": sum(c["hit5"] for c in g), "empty": sum(c["empty"] for c in g),
            "data": sum(c.get("why") == "data" for c in g), "match": sum(c.get("why") == "match" for c in g), "rank": sum(c.get("why") == "rank" for c in g),
            "p50": round(pct([c["ms"] for c in g], 0.5), 1), "p95": round(pct([c["ms"] for c in g], 0.95), 1)}
    g = [c for c in cases if c["split"] == s]
    if g:
        summary[s]["ALL"] = {"n": len(g), "r1": sum(c["hit1"] for c in g), "r5": sum(c["hit5"] for c in g), "empty": sum(c["empty"] for c in g),
                             "data": sum(c.get("why") == "data" for c in g), "match": sum(c.get("why") == "match" for c in g),
                             "rank": sum(c.get("why") == "rank" for c in g),
                             "p50": round(pct([c["ms"] for c in g], 0.5), 1), "p95": round(pct([c["ms"] for c in g], 0.95), 1)}
for s, classes in summary.items():
    print(f"\n== {s}   (percent of queries)\n{'class':20s} {'n':>4s} {'r@1':>5s} {'r@5':>5s} {'data':>5s} {'match':>5s} {'rank':>5s} {'empty':>5s} {'p50ms':>6s} {'p95ms':>6s}")
    for cls, x in classes.items():
        p = lambda v: f"{100 * v / x['n']:5.1f}"
        print(f"{cls:20s} {x['n']:4d} {p(x['r1'])} {p(x['r5'])} {p(x['data'])} {p(x['match'])} {p(x['rank'])} {p(x['empty'])} {x['p50']:6.0f} {x['p95']:6.0f}")
if cases[0]["bytes"] is not None:    # the US set: what each query read (with COLD=1, from an empty cache)
    b, t = [c["bytes"] / 1e6 for c in cases], [c["first_ms"] for c in cases]
    print(f"MB read per query: mean {sum(b) / len(b):.2f}, p50 {pct(b, 0.5):.2f}, p95 {pct(b, 0.95):.2f}, max {max(b):.2f}; first answer p50 {pct(t, 0.5):.0f} ms, p95 {pct(t, 0.95):.0f} ms")
    for cls in dict.fromkeys(c["cls"] for c in cases):
        g = [c["bytes"] / 1e6 for c in cases if c["cls"] == cls]
        print(f"  {cls:20s} mean {sum(g) / len(g):6.2f}  p50 {pct(g, 0.5):6.2f}  p95 {pct(g, 0.95):6.2f}")
json.dump({"summary": summary, "failures": [c for c in cases if not c["hit5"]]}, open(out_path, "w"), indent=0)
