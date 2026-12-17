"""Build the search quality evaluation set for North Carolina from data outside the search index.

    uv run --with duckdb python -I scripts/searchq/make_eval.py data/searchq data/searchq/eval_cases.jsonl

Inputs (scripts/searchq/fetch_overture.py): Overture places of every category with their street addresses, Overture address
points (National Address Database for NC) and Overture locality divisions. Nothing here reads the search index or runs search.

One JSON object per line: {"id", "cls", "split", "q", "focus": [lat, lon] or null, "truth": {...}}. `split` is "dev" or "held",
decided by the target entity, so every query about one address or place is on the same side. Deterministic.
"""
import hashlib
import json
import math
import random
import re
import sys
import unicodedata

import duckdb

d, out_path = sys.argv[1], sys.argv[2]
P = f"'{d}/overture_places_north-carolina.parquet'"
A = f"'{d}/overture_addresses_north-carolina.parquet'"
L = f"'{d}/overture_localities_north-carolina.parquet'"
con = duckdb.connect()
rng = random.Random(20261216)

TRI = (35.65, 36.15, -79.20, -78.45)   # lat0, lat1, lon0, lon1: Durham, Raleigh, Chapel Hill, Cary
DURHAM = [35.994, -78.8986]


def in_tri(lat, lon):
    return TRI[0] <= lat <= TRI[1] and TRI[2] <= lon <= TRI[3]


def dist(a, b):
    p = math.pi / 180
    h = math.sin((b[0] - a[0]) * p / 2) ** 2 + math.cos(a[0] * p) * math.cos(b[0] * p) * math.sin((b[1] - a[1]) * p / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


def split(entity):
    return "held" if int(hashlib.md5(entity.encode()).hexdigest(), 16) % 10 < 3 else "dev"


def focus_near(entity, lat, lon):
    """The user's location: 2 to 12 km from the target, fixed per entity."""
    r = random.Random(entity)
    km, a = r.uniform(2, 12), r.uniform(0, 2 * math.pi)
    return [round(lat + km / 111 * math.sin(a), 5), round(lon + km / (111 * math.cos(math.radians(lat))) * math.cos(a), 5)]


def typo(text, entity):
    """One edit (swap, drop, double or wrong letter) inside the longest alphabetic word of 5+ letters, or None."""
    r = random.Random("typo" + entity)
    words = [m for m in re.finditer(r"[A-Za-z]{5,}", text)]
    if not words:
        return None
    m = max(words, key=lambda m: len(m.group()))
    w = m.group()
    i = r.randrange(1, len(w) - 1)
    kind = r.randrange(4)
    if kind == 0:
        if w[i] == w[i + 1]:
            kind = 1
        else:
            w2 = w[:i] + w[i + 1] + w[i] + w[i + 2:]
    if kind == 1:
        w2 = w[:i] + w[i + 1:]
    elif kind == 2:
        w2 = w[:i] + w[i] + w[i:]
    elif kind == 3:
        c = r.choice([x for x in "aeiourstln" if x != w[i].lower()])
        w2 = w[:i] + c + w[i + 1:]
    return text[:m.start()] + w2 + text[m.end():]


LONG = {"rd": "Road", "st": "Street", "dr": "Drive", "ave": "Avenue", "av": "Avenue", "blvd": "Boulevard", "ln": "Lane",
        "ct": "Court", "pl": "Place", "pkwy": "Parkway", "cir": "Circle", "hwy": "Highway", "trl": "Trail", "ter": "Terrace",
        "n": "North", "s": "South", "e": "East", "w": "West", "ne": "Northeast", "nw": "Northwest", "se": "Southeast", "sw": "Southwest"}
SHORT = {v.lower(): k.title() if len(k) > 2 else k.upper() for k, v in LONG.items() if k != "av"}
UNIT = re.compile(r"[,\s]+((ste|suite|unit|apt|bldg|building|#)\.?\s*#?\s*[\w-]+|#\s*[\w-]+)\s*$", re.I)
STREETISH = re.compile(r"^\d+\s+[A-Za-z][A-Za-z .'-]*\b(rd|st|dr|ave|blvd|ln|ct|pl|pkwy|cir|hwy|trl|ter|way|road|street|drive|avenue|boulevard|lane|court|"
                       r"parkway|circle)\.?(\s+(n|s|e|w|ne|nw|se|sw))?$", re.I)


def lengthen(s):
    return " ".join(LONG.get(w.lower().rstrip("."), w) for w in s.split())


def abbreviate(s):
    return " ".join(SHORT.get(w.lower(), w) for w in s.split())


def addr_typing(base):
    num, rest = base.split(None, 1)
    ws = rest.split()
    w = ws[0]
    if w.lower().rstrip(".") in LONG and len(w) <= 2 and len(ws) > 1:
        return f"{num} {w} {ws[1][:max(3, len(ws[1]) * 2 // 3)]}".lower()
    return f"{num} {w[:max(3, len(w) * 2 // 3)]}".lower()


cases = []


def add(cls, entity, q, focus, truth):
    if not q:
        return
    cases.append({"id": f"{cls}:{len(cases)}", "cls": cls, "split": split(entity), "q": q, "focus": focus, "truth": truth})


def sample(rows, n, key):
    rows = sorted(rows, key=lambda r: hashlib.md5(("s" + str(key(r))).encode()).hexdigest())
    return rows[:n]


def q(sql):
    return con.execute(sql).fetchall()


def norm(s):
    s = unicodedata.normalize("NFKD", (s or "").casefold()).encode("ascii", "ignore").decode().replace("'", "").replace("&", " and ")
    return " ".join(re.findall(r"[a-z0-9]+", s))


GOOD = """confidence >= 0.9 AND coalesce(operating_status, 'open') = 'open' AND region IN ('US-NC', 'NC')
    AND len(list_filter(datasets, lambda x: x NOT IN ('Overture', 'Overture-signals', 'BrightQuery'))) > 0"""

# ---------------------------------------------------------------- business street addresses (independent of the NAD)
biz, units, seen = [], [], set()
for i, addr, loc, zc, lat, lon in q(f"""SELECT id, street_address, locality, postcode, lat, lon FROM {P}
        WHERE {GOOD} AND street_address IS NOT NULL AND locality IS NOT NULL AND postcode IS NOT NULL ORDER BY id"""):
    a = " ".join(addr.replace(",", " ").split())
    m = UNIT.search(a)
    base = a[:m.start()].strip() if m else a
    if not STREETISH.match(base) or not re.match(r"^2[78]\d{3}", zc):
        continue
    k = (norm(lengthen(base)), zc[:5])
    if k in seen:
        continue
    seen.add(k)
    t = {"kind": "address", "lat": lat, "lon": lon, "addr": base, "city": loc.strip(), "zip": zc[:5]}
    if m:
        units.append((i, t, a[m.start():].strip(" ,")))
    else:
        biz.append((i, t))
tri_biz = sample([b for b in biz if in_tri(b[1]["lat"], b[1]["lon"])], 200, lambda r: r[0])
far_biz = sample([b for b in biz if not in_tri(b[1]["lat"], b[1]["lon"])], 120, lambda r: r[0])
for e, t in tri_biz:
    f = focus_near(e, t["lat"], t["lon"])
    a, c, z = t["addr"], t["city"], t["zip"]
    add("addr_full", e, a, f, t)
    add("addr_typing", e, addr_typing(a), f, t)
    add("addr_long", e, lengthen(a) if lengthen(a) != a else None, f, t)
    add("addr_city", e, f"{a} {c}", f, t)
    add("addr_comma", e, f"{a}, {c}, NC {z}", f, t)
    add("addr_zip", e, f"{a} {z}", f, t)
    add("addr_state", e, f"{a} nc", f, t)
    add("addr_typo", e, typo(a, e), f, t)
for e, t, u in sample([u for u in units if in_tri(u[1]["lat"], u[1]["lon"])], 120, lambda r: r[0]):
    add("addr_unit", e, f"{t['addr']} {u}", focus_near(e, t["lat"], t["lon"]), t)
for e, t in far_biz:
    add("addr_far", e, f"{t['addr']}, {t['city']}", DURHAM, t)

# ---------------------------------------------------------------- residential and other address points (NAD)
rows = q(f"""SELECT number, street, postcode, postal_city, lat, lon FROM {A}
    WHERE regexp_matches(number, '^[0-9]+$') AND street IS NOT NULL AND postal_city IS NOT NULL AND postcode IS NOT NULL
      AND regexp_matches(street, ' (Road|Street|Drive|Avenue|Lane|Court|Place|Circle|Way|Boulevard|Trail)$')
      AND hash(number || street || postcode) % 101 = 7 ORDER BY street, postcode, number""")


def titled(s):
    return " ".join(w if re.match(r"^\d", w) else (w[:1] + w[1:].lower()) for w in s.split())


res, far_res = [], []
for num, st, zc, city, lat, lon in rows:
    t = {"kind": "address", "lat": lat, "lon": lon, "addr": f"{num} {titled(st)}", "city": titled(city.title()), "zip": zc}
    (res if in_tri(lat, lon) else far_res).append((f"nad:{num}:{st}:{zc}", t))
for e, t in sample(res, 250, lambda r: r[0]):
    f = focus_near(e, t["lat"], t["lon"])
    add("res_abbrev", e, abbreviate(t["addr"]).lower(), f, t)
    add("res_comma", e, f"{t['addr']}, {t['city']}, NC", f, t)
for e, t in sample(far_res, 150, lambda r: r[0]):
    add("res_far", e, f"{abbreviate(t['addr'])} {t['city']} nc", DURHAM, t)

# a house number that no source has, on a street that exists
cand = sample(res, 900, lambda r: "m" + r[0])[:500]
n = 0
for e, t in cand:
    num, rest = t["addr"].split(None, 1)
    have = {r[0] for r in q(f"SELECT number FROM {A} WHERE postcode = '{t['zip']}' AND lower(street) = '{rest.lower().replace(chr(39), chr(39) * 2)}'")}
    new = next((str(int(num) + k) for k in (2, 4, 6, -2, 3, 5, 8, 10, 1) if int(num) + k > 0 and str(int(num) + k) not in have), None)
    if not new or len(have) < 4:
        continue
    add("res_missing_number", e, f"{new} {abbreviate(rest)}".lower(), focus_near(e, t["lat"], t["lon"]),
        {"kind": "street", "lat": t["lat"], "lon": t["lon"], "street": rest, "city": t["city"], "addr": f"{new} {rest}"})
    n += 1
    if n == 150:
        break

# ---------------------------------------------------------------- places of every category
FOOD = {"restaurant", "casual_eatery", "fast_food_restaurant", "coffee_shop", "cafe", "bar", "smoothie_juice_bar", "food_court"}
places = q(f"""SELECT id, name, coalesce(basic_category, ''), coalesce(cat, ''), coalesce(brand, ''), locality, lat, lon, confidence
    FROM {P} WHERE {GOOD} AND name IS NOT NULL AND locality IS NOT NULL AND cat IS NOT NULL ORDER BY id""")
byname = {}
for p in places:
    byname.setdefault(norm(p[1]), []).append((p[6], p[7]))


def usable(p):
    name = p[1]
    return (4 <= len(name) <= 40 and re.match(r"^[\x20-\x7e]+$", name) and not re.search(r",|\b(llc|inc|md|dds|pllc|pa)\b\.?$|\||:|\(", name, re.I)
            and len(name.split()) <= 6 and not p[4])


def unique(p, focus):
    return sum(1 for c in byname[norm(p[1])] if dist(c, focus) < 40000 and dist(c, (p[6], p[7])) > 400) == 0


food, other, far = [], [], []
for p in places:
    if not usable(p):
        continue
    t = {"kind": "poi", "lat": p[6], "lon": p[7], "name": p[1], "city": p[5].strip(), "cat": p[3]}
    if in_tri(p[6], p[7]):
        f = focus_near(p[0], p[6], p[7])
        if unique(p, f):
            (food if p[2] in FOOD else other).append((p[0], t, f))
    elif len(byname[norm(p[1])]) == 1:
        far.append((p[0], t, DURHAM))
food, other = sample(food, 220, lambda r: r[0]), sample(other, 500, lambda r: r[0])
for e, t, f in food:
    add("poi_food_name", e, t["name"], f, t)
for e, t, f in other:
    add("poi_other_name", e, t["name"], f, t)
mixed = sample(food[:110] + other[:250], 360, lambda r: "v" + r[0])
for e, t, f in mixed:
    name = t["name"]
    if len(name) >= 8:
        add("poi_typing", e, name[:max(5, len(name) * 2 // 3)].rstrip().lower(), f, t)
    add("poi_typo", e, typo(name, e), f, t)
    add("poi_name_city", e, f"{name} {t['city']}".lower(), f, t)
    add("poi_comma", e, f"{name}, {t['city']}, NC", f, t)
for e, t, f in sample(mixed, 150, lambda r: "nf" + r[0]):
    add("poi_nofocus", e, f"{name if False else t['name']} {t['city']}", None, t)
for e, t, f in sample(far, 200, lambda r: r[0]):
    add("poi_far", e, f"{t['name']} {t['city']}", f, t)

# ---------------------------------------------------------------- landmarks: parks, airports, universities, malls, museums, stadiums
lm = [p for p in places if re.search(r"^(park|airport|college_university|shopping_mall|museum|.*stadium.*|hospital|state_park|zoo|botanical_garden)$", p[3])
      and re.match(r"^[\x20-\x7e]{6,45}$", p[1]) and not p[4] and p[8] >= 0.95]
tri_lm = [p for p in lm if in_tri(p[6], p[7])]
for p in sample(tri_lm, 160, lambda r: "lm" + r[0]):
    f = focus_near(p[0], p[6], p[7])
    if unique(p, f):
        add("landmark", p[0], p[1].lower(), f, {"kind": "landmark", "lat": p[6], "lon": p[7], "name": p[1], "city": p[5], "cat": p[3]})

# ---------------------------------------------------------------- towns
towns = q(f"SELECT id, name, lat, lon, population FROM {L} WHERE subtype = 'locality' AND class IN ('city', 'town', 'village') AND population > 500 ORDER BY id")
tn = {}
for t_ in towns:
    tn[norm(t_[1])] = tn.get(norm(t_[1]), 0) + 1
towns = [t_ for t_ in towns if tn[norm(t_[1])] == 1]
for i, name, lat, lon, pop in sample(towns, 150, lambda r: r[0]):
    t = {"kind": "town", "lat": lat, "lon": lon, "name": name}
    add("town", i, name.lower(), DURHAM, t)
    add("town_state", i, f"{name}, NC", DURHAM, t)
    add("town_typo", i, (typo(name, i) or "").lower(), DURHAM, t)

# ---------------------------------------------------------------- a chain near the user
brands = q(f"""SELECT brand, list([lat, lon]) FROM {P} WHERE {GOOD} AND brand IS NOT NULL
    AND basic_category IN ('restaurant', 'casual_eatery', 'fast_food_restaurant', 'coffee_shop', 'cafe', 'grocery_store', 'gas_station', 'pharmacy_and_drug_store',
        'convenience_store', 'department_store', 'superstore', 'bank_or_credit_union', 'discount_store', 'hardware_store')
    AND lat BETWEEN {TRI[0]} AND {TRI[1]} AND lon BETWEEN {TRI[2]} AND {TRI[3]}
    GROUP BY brand HAVING count(*) >= 12 ORDER BY count(*) DESC, brand LIMIT 45""")
for b, pts in brands:
    for k in range(4):
        r = random.Random(f"{b}{k}")
        f = [round(r.uniform(35.75, 36.05), 4), round(r.uniform(-79.05, -78.60), 4)]
        near = min(dist(f, p) for p in pts)
        add("brand_near", "brand:" + b, b.lower(), f, {"kind": "brand", "name": b, "nearest_m": round(near)})

# ---------------------------------------------------------------- "coffee in raleigh"
CATS = [("coffee", "coffee"), ("gas station", "fuel"), ("gas", "fuel"), ("pharmacy", "pharmacy"), ("pizza", "pizza"), ("grocery store", "grocery"),
        ("hotels", "hotel"), ("restaurants", "restaurant"), ("mexican", "mexican"), ("bank", "bank"), ("sushi", "sushi"), ("parking", "parking")]
CITIES = ["Raleigh", "Durham", "Chapel Hill", "Cary", "Apex", "Wake Forest", "Asheville", "Wilmington", "Greensboro", "Charlotte"]
centres = {name: (lat, lon) for name, lat, lon in q(f"""SELECT name, lat, lon FROM {L} WHERE subtype = 'locality'
    AND name IN ({','.join(repr(c) for c in CITIES)}) AND class IN ('city', 'town') ORDER BY population NULLS FIRST""")}
for text, cid in CATS:
    for city in CITIES:
        e = f"cat:{cid}:{city}"
        r = random.Random(e + text)
        tpl = r.choice(["{c} in {x}", "{c} in {x}", "{c} {x}", "{c} near {x}"])
        lat, lon = centres[city]
        focus = DURHAM if city != "Durham" else [35.78, -78.64]
        add("category_city", e, tpl.format(c=text, x=city.lower()), focus, {"kind": "category", "category": cid, "lat": lat, "lon": lon, "city": city})

with open(out_path, "w") as fh:
    for c in cases:
        fh.write(json.dumps(c, sort_keys=True) + "\n")
counts = {}
for c in cases:
    k = counts.setdefault(c["cls"], [0, 0])
    k[c["split"] == "held"] += 1
for k, (a_, b_) in counts.items():
    print(f"{k:20s} dev {a_:4d}  held {b_:4d}")
print(len(cases), "cases")
