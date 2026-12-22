"""NAV-7: US-wide route correctness harness. One command, resumable.

  uv run --with pmtiles --with osmium --with numpy python scripts/nav/us_sanity.py all [--work data/nav7] [--jobs 3]

Steps (each skips finished work, so a stopped run is continued by the same command):

  mirror   the published US cells (public bucket, `cells/us-20261215-v1`: cells.json and three PMTiles files, read with resumable GETs)
           unpacked into `work/cells/<level>/<z>/<x>/<y>.cell.xz`, every cell checked against the sha256 of the published cells.json
  pool     one pass over each state's filtered OSM extract (data/ww20/filt) -> sampled road nodes in the national component, ferry ends,
           cells near zoom-6 tile edges, and every way carrying a vehicle limit or an access ban (the independent restriction table)
  trips    the seeded trip set (>= 1,000, all 50 states and DC) -> scripts/nav/us_trips.json (committed)
  run      every trip routed with `lowbridge-cells batch`, one process a trip (timeout, peak memory), rows in work/results/<config>.jsonl
  check    detectors over the rows (no route, wrong place, detour, speed, U-turn, loop, service road, restriction violation against the OSM
           table, seam asymmetry, corridor artifact by rerun with a wider corridor) -> work/flags.json
  report   work/summary.json (the numbers of results/nav/NAV-7.md)

No TomTom, no network except the one public bucket (polite: one connection, a User-Agent). Nothing is uploaded anywhere.
"""
from __future__ import annotations

import argparse
import hashlib
import heapq
import json
import math
import os
import random
import re
import subprocess
import sys
import threading
import time
import urllib.request
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASE = "https://pub-beb60f9e073c4c5d991bb0788acb0a90.r2.dev/cells/us-20261215-v1"
UA = {"User-Agent": "lowbridge-nav7-harness"}
SEED = 7007
APP_CONFIG = "auto,end4,pop30"      # what the app ships (CellDirections.config)
WIDE_CONFIG = "auto,end8,buf10"      # the rerun for triage: a corridor far wider than any shipped one
TRIPS_FILE = ROOT / "scripts/nav/us_trips.json"
BIN = ROOT / "engine/swift/LowbridgeEngine/.build/release/lowbridge-cells"
TRIP_TIMEOUT_S = 420

# a US 5-axle tractor-trailer at the federal limits, as scripts/rq/make_trips.py
TRUCK = {"height_m": 4.11, "width_m": 2.59, "length_m": 21.9, "weight_kg": 36287, "axles": 5, "axle_load_kg": 9070,
         "hgv": True, "articulated": True, "hazmat": False}

STATES = ["alabama", "alaska", "arizona", "arkansas", "california", "colorado", "connecticut", "delaware", "district-of-columbia", "florida",
          "georgia", "hawaii", "idaho", "illinois", "indiana", "iowa", "kansas", "kentucky", "louisiana", "maine", "maryland", "massachusetts",
          "michigan", "minnesota", "mississippi", "missouri", "montana", "nebraska", "nevada", "new-hampshire", "new-jersey", "new-mexico",
          "new-york", "north-carolina", "north-dakota", "ohio", "oklahoma", "oregon", "pennsylvania", "rhode-island", "south-carolina",
          "south-dakota", "tennessee", "texas", "utah", "vermont", "virginia", "washington", "west-virginia", "wisconsin", "wyoming"]
# the 51 Geofabrik names, as `us_cells.py` lists them
NAMED_METROS = {  # lat, lon of the centre; points of the pool within 25 km are "in" the metro
    "new-york": (40.7128, -74.0060), "los-angeles": (34.0522, -118.2437), "chicago": (41.8781, -87.6298), "houston": (29.7604, -95.3698),
    "phoenix": (33.4484, -112.0740), "philadelphia": (39.9526, -75.1652), "dallas": (32.7767, -96.7970), "san-francisco": (37.7749, -122.4194),
    "boston": (42.3601, -71.0589), "washington-dc": (38.9072, -77.0369), "seattle": (47.6062, -122.3321), "atlanta": (33.7490, -84.3880),
    "denver": (39.7392, -104.9903), "miami": (25.7617, -80.1918), "detroit": (42.3314, -83.0458), "minneapolis": (44.9778, -93.2650),
    "baltimore": (39.2904, -76.6122), "pittsburgh": (40.4406, -79.9959), "orlando": (28.5383, -81.3792), "portland": (45.5152, -122.6784),
}
TOLL_CORRIDORS = [("new-york", "boston"), ("new-york", "philadelphia"), ("new-york", "washington-dc"), ("philadelphia", "baltimore"),
                  ("chicago", "detroit"), ("orlando", "miami"), ("pittsburgh", "philadelphia"), ("boston", "new-york"),
                  ("houston", "dallas"), ("baltimore", "washington-dc")]
MOUNTAIN_BOXES = {  # lat0, lat1, lon0, lon1
    "colorado-rockies": (37.0, 40.5, -108.5, -105.5), "sierra": (36.0, 39.5, -121.0, -118.0), "cascades": (44.0, 48.5, -122.5, -120.0),
    "appalachia": (35.0, 38.5, -83.5, -79.5), "wasatch-utah": (38.0, 41.5, -112.5, -109.5), "montana-rockies": (45.0, 48.5, -114.5, -110.0),
    "adirondacks-whites": (43.0, 45.0, -75.0, -71.0), "ozarks": (36.0, 37.5, -94.0, -91.0),
}
RESTRICT_KEYS = ("maxheight", "maxweight", "maxweight:hgv", "maxwidth", "maxlength", "maxaxleload", "hgv", "access", "motor_vehicle",
                 "vehicle", "motorcar")
BAD_ACCESS = {"no", "private"}
BUCKETS = {"motorway": "major", "trunk": "major", "primary": "major", "secondary": "mid", "tertiary": "mid", "unclassified": "minor",
           "residential": "minor", "motorway_link": None, "trunk_link": None, "primary_link": None}
K = {"major": 500, "mid": 900, "minor": 1500}


def hav_m(a, b):
    p, q = math.radians(a[0]), math.radians(b[0])
    h = math.sin((q - p) / 2) ** 2 + math.cos(p) * math.cos(q) * math.sin(math.radians(b[1] - a[1]) / 2) ** 2
    return 12742000 * math.asin(min(1, math.sqrt(h)))


def hav_np(lat, lon, c):
    import numpy as np
    p, q = np.radians(lat), math.radians(c[0])
    h = np.sin((q - p) / 2) ** 2 + np.cos(p) * math.cos(q) * np.sin(np.radians(c[1] - lon) / 2) ** 2
    return 12742000 * np.arcsin(np.minimum(1, np.sqrt(h)))


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


# ---------------------------------------------------------------------------------------------------------------- tag parsing
def parse_length_m(v):
    """OSM maxheight / maxwidth / maxlength value -> metres; None for 'default', 'none', 'below_default' and anything unreadable."""
    if v is None:
        return None
    s = str(v).strip().lower().replace(",", ".")
    m = re.fullmatch(r"(\d+)\s*(?:'|ft)\s*(?:(\d+(?:\.\d+)?)\s*(?:\"|in)?)?", s)
    if m:
        return (int(m.group(1)) * 12 + float(m.group(2) or 0)) * 0.0254
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*(m)?", s)
    if m:
        return float(m.group(1))
    return None


def parse_weight_kg(v):
    """OSM maxweight value -> kg (t, kg, lbs, 'st' = short ton); None when unreadable."""
    if v is None:
        return None
    s = str(v).strip().lower().replace(",", ".")
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*(t|kg|lbs?|st|short ton)?", s)
    if not m:
        return None
    x, u = float(m.group(1)), m.group(2)
    return x * {None: 1000, "t": 1000, "kg": 1, "lb": 0.45359237, "lbs": 0.45359237, "st": 907.18474, "short ton": 907.18474}[u]


def way_violations(tags, vehicle):
    """The ways' limits that forbid `vehicle` (dict like TRUCK, or None for a car), from raw OSM tags. Only unconditional, numeric rules."""
    out = []
    t = tags
    if vehicle is None:
        if t.get("access") in BAD_ACCESS and not (t.get("motor_vehicle") not in BAD_ACCESS and "motor_vehicle" in t) and "vehicle" not in t:
            out.append("access=" + t["access"])
        if t.get("motor_vehicle") in BAD_ACCESS:
            out.append("motor_vehicle=" + t["motor_vehicle"])
        return out
    if t.get("hgv") == "no":
        out.append("hgv=no")
    if t.get("motor_vehicle") in BAD_ACCESS and t.get("hgv") not in ("yes", "designated", "permissive"):
        out.append("motor_vehicle=" + t["motor_vehicle"])
    if t.get("access") in BAD_ACCESS and not any(k in t for k in ("motor_vehicle", "vehicle", "hgv")):
        out.append("access=" + t["access"])
    h = parse_length_m(t.get("maxheight"))
    if h is not None and h < vehicle["height_m"]:
        out.append(f"maxheight={t['maxheight']}")
    w = parse_length_m(t.get("maxwidth"))
    if w is not None and w < vehicle["width_m"]:
        out.append(f"maxwidth={t['maxwidth']}")
    ln = parse_length_m(t.get("maxlength"))
    if ln is not None and ln < vehicle["length_m"]:
        out.append(f"maxlength={t['maxlength']}")
    for key in ("maxweight", "maxweight:hgv"):
        kg = parse_weight_kg(t.get(key))
        if kg is not None and kg < vehicle["weight_kg"]:
            out.append(f"{key}={t[key]}")
    ax = parse_weight_kg(t.get("maxaxleload"))
    if ax is not None and ax < vehicle["axle_load_kg"]:
        out.append(f"maxaxleload={t['maxaxleload']}")
    return out


# ---------------------------------------------------------------------------------------------------------------------- mirror
def http(url, start=0, length=None):
    h = dict(UA)
    if start or length:
        h["Range"] = f"bytes={start}-{start + length - 1 if length else ''}"
    for attempt in range(5):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=120)
        except OSError:
            time.sleep(2 ** attempt)
    raise SystemExit(f"could not read {url.rsplit('/', 1)[-1]}")


def cmd_mirror(a):
    from pmtiles.reader import MmapSource, Reader
    from pmtiles.tile import zxy_to_tileid  # noqa: F401
    work = Path(a.work)
    mdir = work / "mirror"
    mdir.mkdir(parents=True, exist_ok=True)
    done = work / "cells" / ".verified"
    if done.exists():
        log("mirror: cells already unpacked and verified")
        return
    for name in ("cells.json", "hw.pmtiles", "mid.pmtiles", "local.pmtiles"):
        f = mdir / name
        head = http(f"{BASE}/{name}", 0, 1)
        total = int(head.headers["Content-Range"].split("/")[1])
        head.close()
        have = f.stat().st_size if f.exists() else 0
        if have < total:
            log(f"mirror: {name} {have}/{total} bytes")
            with open(f, "ab") as out:
                r = http(f"{BASE}/{name}", have)
                while chunk := r.read(1 << 20):
                    out.write(chunk)
        assert f.stat().st_size == total, name
    index = json.loads((mdir / "cells.json").read_text())
    (work / "cells").mkdir(parents=True, exist_ok=True)
    (work / "cells" / "cells.json").write_bytes((mdir / "cells.json").read_bytes())
    bad = 0
    for level in index["levels"]:
        rows = [c for c in index["cells"] if c["level"] == level]
        with open(mdir / f"{level}.pmtiles", "rb") as fh:
            rd = Reader(MmapSource(fh))
            for c in rows:
                p = work / "cells" / f"{c['key']}.cell.xz"
                if p.exists() and p.stat().st_size == c["size"]:
                    continue
                data = rd.get(c["zoom"], c["x"], c["y"])
                if data is None or hashlib.sha256(data).hexdigest() != c["sha256"]:
                    bad += 1
                    continue
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(data)
        log(f"mirror: {level} {len(rows)} cells, {bad} bad so far")
    if bad:
        raise SystemExit(f"{bad} cells failed their sha256")
    done.write_text(f"{len(index['cells'])} cells verified against {BASE}/cells.json\n")


# ------------------------------------------------------------------------------------------------------------------------ pool
def z6_tile(lat, lon):
    n = 64
    x = (lon + 180) / 360 * n
    y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n
    return x, y


def pool_state(args):
    import numpy as np
    import osmium
    state, pbf, scc_dir, out, seed = args
    if Path(out).exists():
        return state, "skipped"
    rng = random.Random(f"{seed}-{state}")
    res = {b: [] for b in K}
    seen = Counter()
    edge, ferry, limits = [], [], []
    nways = 0
    fp = osmium.FileProcessor(pbf).with_locations().with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
    for w in fp:
        tags = w.tags
        hw = tags.get("highway")
        nways += 1
        try:
            nodes = w.nodes
            first, last = nodes[0], nodes[len(nodes) - 1]
            if not (first.location.valid() and last.location.valid()):
                continue
        except Exception:
            continue
        if tags.get("route") == "ferry" or (hw is None and tags.get("ferry")):
            if len(ferry) < 400:
                ferry.append([w.id, first.ref, first.location.lat, first.location.lon, last.ref, last.location.lat, last.location.lon, tags.get("name", "")])
            continue
        if hw is None:
            continue
        n = first if rng.random() < .5 else last
        lat, lon = n.location.lat, n.location.lon
        b = BUCKETS.get(hw)
        if b and tags.get("access") not in BAD_ACCESS and tags.get("tunnel") != "yes":
            seen[b] += 1
            item = [n.ref, lat, lon]
            if len(res[b]) < K[b] * 2:
                res[b].append(item)
            else:
                j = rng.randrange(seen[b])
                if j < K[b] * 2:
                    res[b][j] = item
            if b != "minor" or rng.random() < .3:
                x, y = z6_tile(lat, lon)
                d = min(x % 1, 1 - x % 1, y % 1, 1 - y % 1) * 40075 * math.cos(math.radians(lat)) / 64
                if d < 3.0:
                    seen["edge"] += 1
                    item = [n.ref, lat, lon, int(x), int(y)]
                    if len(edge) < 600:
                        edge.append(item)
                    else:
                        j = rng.randrange(seen["edge"])
                        if j < 600:
                            edge[j] = item
        if any(tags.get(k) for k in RESTRICT_KEYS):
            t = {k: tags.get(k) for k in RESTRICT_KEYS if tags.get(k)}
            if way_violations(t, TRUCK) or way_violations(t, None):
                mid = nodes[len(nodes) // 2].location
                limits.append([w.id, hw, t, mid.lat, mid.lon])
    # keep only nodes of the national component (or an island of Alaska/Hawaii), and name its component
    ids = np.load(Path(scc_dir) / "kept_ids.npy", mmap_mode="r")
    comp = np.load(Path(scc_dir) / "kept_comp.npy", mmap_mode="r")

    def comps(items):
        refs = np.array([i[0] for i in items], dtype=np.int64)
        if not len(refs):
            return []
        j = np.minimum(np.searchsorted(ids, refs), len(ids) - 1)
        ok = ids[j] == refs
        return [i + [int(comp[jj])] for i, jj, o in zip(items, j, ok) if o]
    samples = {b: comps(res[b])[:K[b]] for b in K}
    fe = []
    for f in ferry:
        for ref, la, lo in ((f[1], f[2], f[3]), (f[4], f[5], f[6])):
            c = comps([[ref, la, lo]])
            if c:
                fe.append([f[0], f[7]] + c[0])
    Path(out).write_text(json.dumps({"state": state, "ways": nways, "samples": samples, "edge": comps(edge), "ferry": fe, "limits": limits}))
    return state, f"{nways} ways, {sum(len(v) for v in samples.values())} samples, {len(limits)} restricted ways, {len(fe)} ferry ends"


def cmd_pool(a):
    work = Path(a.work)
    pdir = work / "pool"
    pdir.mkdir(parents=True, exist_ok=True)
    filt = Path(a.filt)
    jobs = sorted(((s, str(filt / f"{s}.osm.pbf"), str(Path(a.scc)), str(pdir / f"{s}.json"), SEED) for s in STATES),
                  key=lambda j: -Path(j[1]).stat().st_size)
    with ThreadPoolExecutor(1) as _:
        pass
    import multiprocessing as mp
    with mp.get_context("spawn").Pool(a.jobs) as pool:
        for s, msg in pool.imap_unordered(pool_state, jobs):
            log("pool:", s, msg)


# ------------------------------------------------------------------------------------------------------------------------ trips
def load_pool(work):
    pools = {}
    for s in STATES:
        f = Path(work) / "pool" / f"{s}.json"
        if f.exists():
            pools[s] = json.loads(f.read_text())
    return pools


def pt(p, state, cls=None):
    return {"lat": round(p[1], 6), "lon": round(p[2], 6), "state": state, "comp": p[-1] if len(p) > 3 else 0, "cls": cls}


def make_trips(pools, seed=SEED, truck_n=100):
    """The seeded trip set. A trip is {id, stratum, mode, origin, destination, expect: route | no_connection, ...}."""
    rng = random.Random(seed)
    trips = []

    def add(stratum, o, d, mode="car", **extra):
        if o is d or hav_m((o["lat"], o["lon"]), (d["lat"], d["lon"])) < 800:
            return False
        exp = "route" if o["comp"] == d["comp"] else "no_connection"
        trips.append({"id": f"{stratum}-{len([t for t in trips if t['stratum'] == stratum]):03d}", "stratum": stratum, "mode": mode,
                      "origin": {"lat": o["lat"], "lon": o["lon"]}, "destination": {"lat": d["lat"], "lon": d["lon"]},
                      "origin_state": o["state"], "dest_state": d["state"], "expect": exp, **extra})
        return True

    allpts = {s: [pt(p, s, b) for b in ("major", "mid", "minor") for p in pools[s]["samples"][b]] for s in pools}
    flat = [p for s in sorted(allpts) for p in allpts[s]]
    main = [p for p in flat if p["comp"] == 0]

    def near(p, q, lo, hi):
        return lo <= hav_m((p["lat"], p["lon"]), (q["lat"], q["lon"])) / 1000 <= hi

    def pick(cands, anchor, lo, hi, n=400):
        for _ in range(n):
            q = rng.choice(cands)
            if near(anchor, q, lo, hi):
                return q
        return None

    # coverage: every state, six trips (local, regional, long) whose origin is in it
    for s in sorted(allpts):
        own = [p for p in allpts[s] if p["comp"] == 0] if s not in ("alaska", "hawaii") else allpts[s]
        if not own:
            continue
        for lo, hi in ((3, 15), (15, 60), (30, 150), (60, 300), (5, 25), (100, 450)):
            o = rng.choice(own)
            pool_ = own if hi < 100 or s in ("alaska", "hawaii") else main
            d = pick([p for p in pool_ if p["comp"] == o["comp"]], o, lo, hi)
            if d:
                add("state", o, d)
    # metro-to-metro and inside a metro
    import numpy as np
    mlat, mlon = np.array([p["lat"] for p in main]), np.array([p["lon"] for p in main])
    mp_ = {m: [main[i] for i in np.nonzero(hav_np(mlat, mlon, c) < 25000)[0]] for m, c in NAMED_METROS.items()}
    near_metro = np.zeros(len(main), bool)
    for c in NAMED_METROS.values():
        near_metro |= hav_np(mlat, mlon, c) < 60000
    names = [m for m in mp_ if len(mp_[m]) >= 20]
    for _ in range(80 if names else 0):
        m = rng.choice(names)
        o, d = rng.sample(mp_[m], 2)
        add("metro-local", o, d)
    made = 0
    for _ in range(2000 if len(names) > 1 else 0):
        m, n = rng.sample(names, 2)
        if made < 130 and hav_m(NAMED_METROS[m], NAMED_METROS[n]) < 1_300_000:
            made += add("metro-to-metro", rng.choice(mp_[m]), rng.choice(mp_[n]))
    for m, n in TOLL_CORRIDORS:
        if m in mp_ and n in mp_ and len(mp_[m]) >= 20 and len(mp_[n]) >= 20:
            for _ in range(5):
                add("toll-corridor", rng.choice(mp_[m]), rng.choice(mp_[n]))
    # rural: roads of the minor and mid buckets away from every metro
    rural = [main[i] for i in np.nonzero(~near_metro)[0]]
    for _ in range(140 if rural else 0):
        o = rng.choice(rural)
        d = pick(rural, o, 15, 220)
        if d:
            add("rural", o, d)
    # cross-state: different states, 30 to 700 km
    for _ in range(140):
        o = rng.choice(main)
        d = pick([p for p in main if p["state"] != o["state"]], o, 30, 700, 300)
        if d:
            add("cross-state", o, d)
    # border towns: a pair of points on both sides of a state line, close together
    mstate = np.array([p["state"] for p in main])
    made = 0
    for _ in range(3000):
        if made >= 140:
            break
        i = rng.randrange(len(main))
        o = main[i]
        dd = hav_np(mlat, mlon, (o["lat"], o["lon"]))
        cand = np.nonzero((dd > 1500) & (dd < 30000) & (mstate != o["state"]))[0]
        if len(cand):
            made += add("border", o, main[int(rng.choice(list(cand)))])
    # zoom-6 tile seams (the build blocks): both ends within 3 km of a tile edge, in neighbouring tiles
    edges = [dict(pt(p, s), tile=(p[3], p[4])) for s in sorted(pools) for p in pools[s]["edge"] if p[-1] == 0]
    for _ in range(100 if edges else 0):
        o = rng.choice(edges)
        for _ in range(300):
            d = rng.choice(edges)
            if d["tile"] != o["tile"] and abs(d["tile"][0] - o["tile"][0]) + abs(d["tile"][1] - o["tile"][1]) == 1 and near(o, d, 2, 40):
                add("tile-seam", o, d)
                break
    # ferries: ends of OSM ferry ways in the national component
    fe = [(s, f) for s in sorted(pools) for f in pools[s]["ferry"] if f[-1] == 0]
    byway = defaultdict(list)
    for s, f in fe:
        byway[f[0]].append((s, f))
    pairs = [v for v in byway.values() if len(v) == 2]
    rng.shuffle(pairs)
    for (s1, f1), (s2, f2) in pairs[:50]:
        add("ferry", pt([f1[2], f1[3], f1[4], f1[5]], s1), pt([f2[2], f2[3], f2[4], f2[5]], s2), ferry=f1[1])
    # Alaska and Hawaii: inside each island or road system, and between the ones with no road
    for s in ("alaska", "hawaii"):
        by = defaultdict(list)
        for p in allpts.get(s, []):
            by[p["comp"]].append(p)
        for c, ps in sorted(by.items(), key=lambda kv: -len(kv[1])):
            if len(ps) >= 20:
                for _ in range(10):
                    o = rng.choice(ps)
                    d = pick(ps, o, 3, 400, 100)
                    if d:
                        add("ak-hi", o, d)
    ak, hi_ = allpts.get("alaska", []), allpts.get("hawaii", [])
    for _ in range(8 if ak and main else 0):
        add("ak-hi-noroad", rng.choice(ak), rng.choice(main))
    for _ in range(8 if hi_ and main else 0):
        add("ak-hi-noroad", rng.choice(hi_), rng.choice(main))
    for _ in range(8 if hi_ else 0):
        o, d = rng.choice(hi_), rng.choice(hi_)
        if o["comp"] != d["comp"]:
            add("ak-hi-noroad", o, d)
    # mountains
    for name, (la0, la1, lo0, lo1) in MOUNTAIN_BOXES.items():
        ps = [p for p in main if la0 <= p["lat"] <= la1 and lo0 <= p["lon"] <= lo1]
        for _ in range(9):
            if len(ps) > 10:
                o = rng.choice(ps)
                d = pick(ps, o, 25, 250, 200)
                if d:
                    add("mountain", o, d, area=name)
    # trucks: next to a restricted way, on both sides (the route has to go round); the same trip as a car for some
    lows = []
    for s in sorted(pools):
        for w in pools[s]["limits"]:
            v = way_violations({k: x for k, x in w[2].items()}, TRUCK)
            if any(x.startswith(("maxheight", "maxweight")) for x in v) and w[1] in ("motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential"):
                lows.append((s, w, v))
    rng.shuffle(lows)
    made = 0
    heavy = [i for i, p in enumerate(main) if p["cls"] in ("major", "mid")]   # a truck is not sampled onto a weight-limited residential street
    for s, w, v in lows:
        if made >= int(truck_n * .7):
            break
        c = {"lat": w[3], "lon": w[4]}
        dd = hav_np(mlat, mlon, (c["lat"], c["lon"]))
        ring = [main[i] for i in np.nonzero((dd > 5000) & (dd < 25000))[0] if main[i]["cls"] in ("major", "mid")]
        if len(ring) < 6:
            continue
        o = rng.choice(ring)
        ang = math.atan2(o["lat"] - c["lat"], (o["lon"] - c["lon"]) * math.cos(math.radians(c["lat"])))
        opp = [p for p in ring if abs(((math.atan2(p["lat"] - c["lat"], (p["lon"] - c["lon"]) * math.cos(math.radians(c["lat"]))) - ang) + math.pi) % (2 * math.pi) - math.pi) > 2.4]
        if not opp:
            continue
        d = rng.choice(opp)
        if add("truck-lowbridge", o, d, mode="truck", restricted_way=w[0], limit=v[0], restricted_state=s):
            made += 1
            if made % 3 == 0:
                add("truck-lowbridge-car", o, d, mode="car", restricted_way=w[0], limit=v[0])
    for _ in range(truck_n - made):
        o = main[rng.choice(heavy)]
        d = pick([main[i] for i in heavy], o, 80, 600, 400)
        if d:
            add("truck-highway", o, d, mode="truck")
    return trips


def check_coverage(trips, minimum=6):
    c = Counter()
    for t in trips:
        c[t["origin_state"]] += 1
        c[t["dest_state"]] += 1
    short = {s: c[s] for s in STATES if c[s] < minimum}
    return c, short


def cmd_trips(a):
    pools = load_pool(a.work)
    missing = [s for s in STATES if s not in pools]
    if missing:
        raise SystemExit(f"pool missing for {missing}; run `pool` first")
    trips = make_trips(pools, truck_n=a.trucks)
    c, short = check_coverage(trips)
    if short:
        raise SystemExit(f"states with fewer than 6 trip ends: {short}")
    if len(trips) < 1000:
        raise SystemExit(f"only {len(trips)} trips")
    TRIPS_FILE.write_text(json.dumps({"seed": SEED, "truck_profile": TRUCK, "trips": trips}, separators=(",", ":")))
    log(f"trips: {len(trips)} in {TRIPS_FILE.relative_to(ROOT)}", dict(Counter(t["stratum"] for t in trips)))


# -------------------------------------------------------------------------------------------------------------------------- run
def route_one(work, trip, config, timeout=TRIP_TIMEOUT_S, extra=()):
    tmp = Path(work) / "tmp"
    tmp.mkdir(exist_ok=True)
    f = tmp / f"{trip['id']}-{os.getpid()}-{threading.get_ident()}.json"
    f.write_text(json.dumps({"truck_profile": TRUCK, "trips": [trip]}))
    t0 = time.time()
    try:
        p = subprocess.run(["nice", str(BIN), "batch", str(Path(work) / "cells"), str(f), "--config", config, *extra],
                           capture_output=True, text=True, timeout=timeout)
        lines = [ln for ln in p.stdout.splitlines() if ln.startswith("{")]
        if lines:
            row = json.loads(lines[-1])
        else:
            row = {"id": trip["id"], "status": "error", "error": "crash", "message": f"exit {p.returncode}: {p.stderr[-200:]}"}
    except subprocess.TimeoutExpired:
        row = {"id": trip["id"], "status": "error", "error": "timeout", "message": f"over {timeout} s"}
    row["wall_s"] = round(time.time() - t0, 1)
    f.unlink(missing_ok=True)
    return row


def run_set(work, trips, config, jobs, name, extra=()):
    out = Path(work) / "results" / f"{name}.jsonl"
    out.parent.mkdir(parents=True, exist_ok=True)
    have = set()
    if out.exists():
        have = {json.loads(ln)["id"] for ln in out.read_text().splitlines() if ln.strip()}
    todo = [t for t in trips if t["id"] not in have]
    log(f"run {name}: {len(have)} done, {len(todo)} to go (config {config}, {jobs} at a time)")
    lock = threading.Lock()
    n = [0]

    def one(t):
        row = route_one(work, t, config, extra=extra)
        with lock:
            with open(out, "a") as fh:
                fh.write(json.dumps(row, separators=(",", ":")) + "\n")
            n[0] += 1
            if n[0] % 25 == 0:
                log(f"run {name}: {n[0]}/{len(todo)}")
    with ThreadPoolExecutor(jobs) as ex:
        list(ex.map(one, todo))
    return read_rows(out)


def read_rows(path):
    p = Path(path)
    return {r["id"]: r for r in (json.loads(ln) for ln in p.read_text().splitlines() if ln.strip())} if p.exists() else {}


def reverse(t):
    r = dict(t)
    r.update(id=t["id"] + "-rev", origin=t["destination"], destination=t["origin"], origin_state=t["dest_state"], dest_state=t["origin_state"])
    return r


def cmd_run(a):
    trips = json.loads(TRIPS_FILE.read_text())["trips"]
    if a.limit:
        trips = trips[::max(1, len(trips) // a.limit)][:a.limit]
    if not BIN.exists():
        raise SystemExit("build first: (cd engine/swift/LowbridgeEngine && swift build -c release --product lowbridge-cells)")
    order = random.Random(1).sample(range(len(trips)), len(trips))   # strata interleaved, so a stopped run is already a sample
    if not a.rev_only:
        run_set(a.work, [trips[i] for i in order], a.config, a.jobs, "app")
    done = read_rows(Path(a.work) / "results/app.jsonl")
    seams = [reverse(t) for t in trips if t["stratum"] in ("tile-seam", "border") and done.get(t["id"], {}).get("status") == "ok"]
    run_set(a.work, seams, a.config, a.jobs, "app-rev")
    retry_timeouts(a)


def retry_timeouts(a):
    """A trip that hit the 7 minute limit on a loaded Mac is routed again, alone, with 30 minutes: timing is not a route failure."""
    work = Path(a.work)
    trips = {t["id"]: t for t in json.loads(TRIPS_FILE.read_text())["trips"]}
    for name in ("app", "app-rev"):
        rows = read_rows(work / "results" / f"{name}.jsonl")
        late = [t for tid, r in rows.items() if r.get("error") == "timeout" and (t := trips.get(tid.removesuffix("-rev")))]
        late = [reverse(t) if name.endswith("rev") else t for t in late][:a.retry_max]
        for t in late:
            out = work / "results" / f"{name}-retry.jsonl"
            if t["id"] in read_rows(out):
                continue
            log(f"retry {t['id']} alone, 30 min limit")
            row = route_one(work, t, a.config, timeout=1800)
            with open(out, "a") as fh:
                fh.write(json.dumps(row, separators=(",", ":")) + "\n")


# ------------------------------------------------------------------------------------------------------------------------ check
def detect(trip, row, table, vehicle):
    """The flags for one routed trip. `table` is {way id: tags}. Returns a list of {kind, detail}."""
    flags = []
    exp = trip["expect"]
    err = row.get("error")
    if row.get("status") != "ok":
        if exp == "route":
            kind = {"timeout": "timeout", "crash": "crash", "not_converged": "not_converged", "trip_too_long": "trip_too_long"}.get(err, "no_route")
            flags.append({"kind": kind, "detail": f"{err}: {row.get('message', '')}"[:200]})
        elif row.get("wall_s", 0) > 20 or row.get("peak_rss_mb", 0) > 1500:
            flags.append({"kind": "no_connection_slow", "detail": f"{err} after {row.get('wall_s')} s, {row.get('peak_rss_mb', 0):.0f} MB"})
        return flags
    if exp == "no_connection":
        flags.append({"kind": "unexpected_route", "detail": f"{row['distance_m'] / 1000:.0f} km"})
    dist, dur = row["distance_m"], row["duration_s"]
    o, d = trip["origin"], trip["destination"]
    straight = hav_m((o["lat"], o["lon"]), (d["lat"], d["lon"]))
    for end, snap in (("origin", row["snap_o"]), ("destination", row["snap_d"])):
        e = trip[end]
        gap = hav_m((e["lat"], e["lon"]), tuple(snap))
        if gap > 600:
            flags.append({"kind": "snap_far", "detail": f"{end} snapped {gap:.0f} m away"})
    edges = row.get("edges", [])
    ferry = any(e[5] & 16 for e in edges)
    if straight > 3000 and dist / straight > 2.0:
        flags.append({"kind": "detour_ferry" if ferry else "detour", "detail": f"{dist / straight:.2f}x the straight line ({straight / 1000:.1f} km)"})
    kmh = dist / max(dur, 1) * 3.6
    if dist > 8000 and kmh < 18 and not ferry:
        flags.append({"kind": "slow_average", "detail": f"{kmh:.0f} km/h over {dist / 1000:.0f} km"})
    if dist > 30000 and kmh > 125:
        flags.append({"kind": "fast_average", "detail": f"{kmh:.0f} km/h over {dist / 1000:.0f} km"})
    # edges: [way, source, target, class, metres, flags]
    cum = [0]
    for e in edges:
        cum.append(cum[-1] + e[4])
    total = cum[-1]
    seen = Counter()
    for i, e in enumerate(edges):
        seen[(e[0], e[1], e[2])] += 1
        mid = (cum[i] + cum[i + 1]) / 2
        interior = mid > 150 and total - mid > 150
        if i + 1 < len(edges) and interior:
            n = edges[i + 1]
            if n[1] == e[2] and n[2] == e[1] and n[0] != 0:
                flags.append({"kind": "u_turn", "detail": f"way {e[0]} then back, {mid / 1000:.1f} km in"})
        if e[3] == 8 and mid > 400 and total - mid > 400 and not (e[5] & 16):
            flags.append({"kind": "service_road", "detail": f"service road way {e[0]} {mid / 1000:.1f} km in"})
    loops = [k for k, v in seen.items() if v > 1]
    if loops:
        flags.append({"kind": "repeated_edge", "detail": f"{len(loops)} edges driven twice, e.g. way {loops[0][0]}"})
    uturn_m = sum(1 for m in row.get("maneuvers", []) if m == "u_turn")
    if uturn_m and not any(f["kind"] == "u_turn" for f in flags):
        flags.append({"kind": "u_turn_maneuver", "detail": f"{uturn_m} u_turn maneuvers"})
    # restrictions: independent OSM table by way id; the first and last 300 m are exempt (destination access)
    bad = {}
    for i, e in enumerate(edges):
        mid = (cum[i] + cum[i + 1]) / 2
        if mid < 300 or total - mid < 300:
            continue
        tags = table.get(e[0])
        if tags and e[0] not in bad:
            v = way_violations(tags, vehicle)
            if v:
                bad[e[0]] = v
    for w, v in list(bad.items())[:3]:
        flags.append({"kind": "restriction", "detail": f"way {w}: {', '.join(v)}"})
    for f in row.get("features", []):
        if vehicle and f["type"] == "maxheight" and f["value"] < vehicle["height_m"] - 1e-6:
            flags.append({"kind": "restriction_selfreport", "detail": f"engine lists maxheight {f['value']} m on way {f['way']}"})
        if vehicle and f["type"] in ("maxweight", "maxweight_hgv") and f["value"] < vehicle["weight_kg"] - 1:
            flags.append({"kind": "restriction_selfreport", "detail": f"engine lists {f['type']} {f['value']} kg on way {f['way']}"})
    if trip.get("restricted_way") and any(e[0] == trip["restricted_way"] for e in edges) and trip["mode"] == "truck":
        flags.append({"kind": "restriction", "detail": f"drives the seeded restricted way {trip['restricted_way']} ({trip.get('limit')})"})
    return flags


def load_table(work):
    table = {}
    for s in STATES:
        f = Path(work) / "pool" / f"{s}.json"
        if f.exists():
            for w in json.loads(f.read_text())["limits"]:
                table[w[0]] = w[2]
    return table


def cmd_check(a):
    work = Path(a.work)
    tj = json.loads(TRIPS_FILE.read_text())
    trips = {t["id"]: t for t in tj["trips"]}
    rows = read_rows(work / "results/app.jsonl")
    rows.update(read_rows(work / "results/app-retry.jsonl"))
    rev = read_rows(work / "results/app-rev.jsonl")
    rev.update(read_rows(work / "results/app-rev-retry.jsonl"))
    table = load_table(work)
    flags = {}
    for tid, row in rows.items():
        t = trips[tid]
        f = detect(t, row, table, TRUCK if t["mode"] == "truck" else None)
        r = rev.get(tid + "-rev")
        if r and row.get("status") == "ok" and r.get("status") == "ok":
            ratio = row["duration_s"] / max(r["duration_s"], 1)
            if abs(math.log(ratio)) > math.log(1.15) and min(row["duration_s"], r["duration_s"]) > 300:
                f.append({"kind": "asymmetric", "detail": f"forward {row['duration_s'] / 60:.1f} min, back {r['duration_s'] / 60:.1f} min"})
        elif r and (row.get("status") == "ok") != (r.get("status") == "ok") and t["expect"] == "route":
            f.append({"kind": "one_way_only", "detail": f"forward {row.get('status')}, back {r.get('status')}"})
        if f:
            flags[tid] = f
    # triage by rerun with a wide corridor: a faster or successful route there is a corridor artifact
    triage_kinds = {"no_route", "not_converged", "detour", "asymmetric", "one_way_only", "slow_average", "u_turn", "repeated_edge"}
    retry = [trips[tid] for tid, f in flags.items() if any(x["kind"] in triage_kinds for x in f)][:a.triage_max]
    if a.triage and retry:
        wide = run_set(a.work, retry, WIDE_CONFIG, a.jobs, "wide")
        for tid, f in flags.items():
            w, r0 = wide.get(tid), rows[tid]
            if not w:
                continue
            if w.get("status") == "ok" and r0.get("status") != "ok":
                f.append({"kind": "corridor_artifact", "detail": "routes with the wide corridor, not with the shipped one"})
            elif w.get("status") == "ok" and r0.get("status") == "ok" and w["duration_s"] < r0["duration_s"] * 0.93:
                f.append({"kind": "corridor_artifact", "detail": f"wide corridor {w['duration_s'] / 60:.1f} min vs {r0['duration_s'] / 60:.1f} min"})
            elif w.get("status") == "ok":
                f.append({"kind": "confirmed_same_wide", "detail": "same route quality with a wide corridor"})
    (work / "flags.json").write_text(json.dumps({"flags": flags}, indent=1))
    log(f"check: {len(flags)} trips flagged of {len(rows)} routed")


# ----------------------------------------------------------------------------------------------------------------------- report
def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(len(xs) * p))] if xs else None


def cmd_report(a):
    work = Path(a.work)
    trips = {t["id"]: t for t in json.loads(TRIPS_FILE.read_text())["trips"]}
    rows = read_rows(work / "results/app.jsonl")
    flags = json.loads((work / "flags.json").read_text())["flags"]
    per = defaultdict(lambda: Counter())
    kinds = Counter()
    for tid, row in rows.items():
        s = trips[tid]["stratum"]
        per[s]["trips"] += 1
        per[s]["ok"] += row.get("status") == "ok"
        fl = [f["kind"] for f in flags.get(tid, [])]
        hard = [k for k in fl if k not in ("confirmed_same_wide", "detour_ferry", "u_turn_maneuver")]
        per[s]["flagged"] += bool(hard)
        for k in set(fl):
            kinds[k] += 1
    secs = [r["seconds"] for r in rows.values() if r.get("status") == "ok"]
    mb = [r["cells"]["fetched_mb"] for r in rows.values() if r.get("status") == "ok" and "cells" in r]
    rss = [r["peak_rss_mb"] for r in rows.values() if "peak_rss_mb" in r]
    out = {"trips": len(rows), "routed_ok": sum(r.get("status") == "ok" for r in rows.values()), "flagged_trips": len(flags),
           "strata": {s: dict(c) for s, c in sorted(per.items())}, "flag_kinds": dict(kinds.most_common()),
           "seconds": {"median": pct(secs, .5), "p95": pct(secs, .95), "max": max(secs, default=None)},
           "fetched_mb": {"median": pct(mb, .5), "p95": pct(mb, .95), "max": max(mb, default=None)},
           "peak_rss_mb": {"median": pct(rss, .5), "p95": pct(rss, .95), "max": max(rss, default=None)},
           "states": len({t["origin_state"] for t in trips.values()} | {t["dest_state"] for t in trips.values()})}
    (work / "summary.json").write_text(json.dumps(out, indent=1))
    print(json.dumps(out, indent=1))


def cmd_all(a):
    cmd_mirror(a)
    if not (Path(a.work) / "pool" / "wyoming.json").exists() or len(list((Path(a.work) / "pool").glob("*.json"))) < len(STATES):
        cmd_pool(a)
    if not TRIPS_FILE.exists():
        cmd_trips(a)
    cmd_run(a)
    cmd_check(a)
    cmd_report(a)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("step", choices=["all", "mirror", "pool", "trips", "run", "check", "report"])
    p.add_argument("--work", default=str(ROOT / "data/nav7"))
    p.add_argument("--filt", default=str(ROOT / "data/ww20/filt"))
    p.add_argument("--scc", default=str(ROOT / "data/ww20/scc"))
    p.add_argument("--jobs", type=int, default=3)
    p.add_argument("--config", default=APP_CONFIG)
    p.add_argument("--limit", type=int, default=0, help="route only about this many trips, spread over the set (a pilot)")
    p.add_argument("--retry-max", type=int, default=12, help="timeouts routed again alone (the rest stay counted as load timeouts)")
    p.add_argument("--triage-max", type=int, default=60)
    p.add_argument("--rev-only", action="store_true", help="skip the forward run: route the reverse of the seam and border trips already done")
    p.add_argument("--trucks", type=int, default=100)
    p.add_argument("--no-triage", dest="triage", action="store_false")
    a = p.parse_args()
    globals()["cmd_" + a.step](a)


if __name__ == "__main__":
    main()
