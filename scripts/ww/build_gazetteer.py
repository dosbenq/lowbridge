"""The bundled US place list: every state, city, town, village and ZIP, so a typed place moves the map before any search shard is there.

  uv run python scripts/ww/build_gazetteer.py data/ussearch app/Search/Sources/LowbridgeSearch/us-places.sqlite [slug,slug]

Built from the per-state fragments of scripts/ww/us_search.py (`states`), so it holds the same OSM and address data as the shards and adds
no source: settlements are OSM places; ZIPs, and how big a place is, come from the address rows (OSM addresses and the public domain address points).
`size` is the number of addresses whose postal city is the place, with a floor for cities; it stands in for population, which most OSM places do not have.
Format and use: docs/interfaces/search.md, "Shards".
"""
import json
import math
import os
import pickle
import re
import sqlite3
import statistics
import sys
import unicodedata
import zlib
from collections import Counter, defaultdict
from functools import lru_cache
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from us_search import STATES  # noqa: E402

KIND = {"state": 0, "city": 1, "town": 2, "village": 3, "hamlet": 4, "suburb": 5, "zip": 6, "postal": 7}
MIN_SIZE = {"city": 0, "town": 0, "village": 0, "hamlet": 25, "suburb": 200}    # smaller ones stay findable in their shard
MIN_AREA, MIN_POSTAL = 500, 200    # a ZIP counts, however few its addresses, when its first three digits are common in the state (not a typing error)
FEDERAL = {"202", "203", "204", "205"}    # ZIPs of one agency or building each: 20500 is the White House
HIGH = bytes(range(128, 256))
# Some states publish few addresses we may use, so a big city there would count as small: the builder's rank 95 is a city of over 100,000 people
FLOOR = {("city", 95): 40_000, ("city", 90): 5_000}
SHORT = {"saint": "st", "mount": "mt", "fort": "ft"}    # as Gazetteer.key in Swift


@lru_cache(200_000)
def key(name):
    s = unicodedata.normalize("NFKD", name.lower())
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"['\u2019\u2018\u02bc`]", "", s)
    return " ".join(SHORT.get(w, w) for w in re.findall(r"[^\W_]+", s))


def metres(a, b, c, d):
    y, x = (c - a) * 111_195, (d - b) * 111_195 * math.cos(math.radians(a))
    return math.hypot(x, y)


def middle(points):
    return statistics.median(p[0] for p in points), statistics.median(p[1] for p in points)


def spread(points, lat, lon):
    """Kilometres from the centre that hold 90% of the addresses, 2 to 40."""
    d = sorted(metres(lat, lon, *p) for p in points)
    return max(2, min(40, math.ceil(d[int(0.9 * (len(d) - 1))] / 1000)))


@lru_cache(200_000)
def split_context(ctx):
    m = re.fullmatch(r"(.*?)\s*(\d{5})?", " ".join(ctx.split()))
    return m.group(1), m.group(2)


def read_state(path):
    """OSM settlements, and by postal city and by ZIP the number of addresses and one position per OSM address or street."""
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    towns, city, zips = [], defaultdict(list), defaultdict(list)
    n_city, n_zip, zip_city = Counter(), Counter(), defaultdict(Counter)

    def address(ctx, n, at):
        name, z = split_context(ctx)
        k = key(name)
        if k:
            n_city[k] += n
            city[k].append(at)
        if z:
            n_zip[z] += n
            zips[z].append(at)
            if name:
                zip_city[z][name] += n

    for (blob,) in db.execute("SELECT rows FROM place"):
        for r in pickle.loads(zlib.decompress(blob)):
            if r[0] == 2 and r[3] in MIN_SIZE:
                towns.append((r[1], r[3], r[4] / 1e7, r[5] / 1e7, r[6]))
            elif r[0] == 0 and r[2]:
                address(r[2], 1, (r[4] / 1e7, r[5] / 1e7))
    for (blob,) in db.execute("SELECT rows FROM addr"):
        for _, ctx, _, a, b, packed in pickle.loads(zlib.decompress(blob)):
            # three varints per house number, and a varint ends at its byte without the high bit; the street's corner stands for all of them
            address(ctx, len(packed.translate(None, HIGH)) // 3, (a / 1e5, b / 1e5))
    return towns, city, zips, n_city, n_zip, zip_city


def rows_for(slug, path):
    towns, city, zips, n_city, n_zip, zip_city = read_state(path)
    code = STATES[slug]
    everywhere = [p for v in zips.values() for p in v] or [p for v in city.values() for p in v] or [t[2:4] for t in towns]
    lat, lon = middle(everywhere)
    state_name = slug.replace("-", " ").title().replace(" Of ", " of ")
    out = [(key(state_name), state_name, code, KIND["state"], lat, lon, sum(n_city.values()), 40)]
    by_key = defaultdict(list)
    for t in towns:
        by_key[key(t[0])].append(t)
    for k, same in by_key.items():
        if not k:
            continue
        # the addresses of a postal city belong to the most important settlement of that name; its namesakes in the state count as small
        same.sort(key=lambda t: (-t[4], t[0]))
        for i, (name, kind, la, lo, rank) in enumerate(same):
            pts = [p for p in city.get(k, []) if metres(la, lo, *p) < 60_000] if i == 0 else []
            size = max(n_city[k] if pts else 0, FLOOR.get((kind, rank), 0))
            if size >= MIN_SIZE[kind]:
                out.append((k, name, code, KIND[kind], la, lo, size, spread(pts, la, lo) if pts else 3))
    for k, n in n_city.items():      # postal cities that are no OSM settlement
        if n >= MIN_POSTAL and k not in by_key and not k.replace(" ", "").isdigit():
            la, lo = middle(city[k])
            out.append((k, k.title(), code, KIND["postal"], la, lo, n, spread(city[k], la, lo)))
    area = Counter()
    for z, n in n_zip.items():
        area[z[:3]] += n
    for z, n in n_zip.items():
        if area[z[:3]] >= min(MIN_AREA, 0.01 * sum(area.values())) or (code == "DC" and z[:3] in FEDERAL):
            la, lo = middle(zips[z])
            town = zip_city[z].most_common(1)
            out.append((z, town[0][0] if town else "", code, KIND["zip"], la, lo, n, spread(zips[z], la, lo)))
    return out


def main():
    work, dest = Path(sys.argv[1]), Path(sys.argv[2])
    slugs = sys.argv[3].split(",") if len(sys.argv) > 3 else sorted(STATES)
    rows, tmp = [], Path(os.environ["GAZETTEER_TMP"]) if "GAZETTEER_TMP" in os.environ else None    # finished states are kept there
    for s in slugs:
        done = tmp / f"{s}.json" if tmp else None
        if done and done.exists():
            new = [tuple(r) for r in json.loads(done.read_text())]
        else:
            new = rows_for(s, work / "frag" / f"{s}.sqlite")
            if done:
                done.write_text(json.dumps(new))
        rows += new
        print(s, len(rows), flush=True)
    # a ZIP lies in one state: keep the state with most of its addresses (border addresses with a neighbour's ZIP are the rest)
    best = {}
    for r in rows:
        if r[3] == KIND["zip"] and (r[0] not in best or r[6] > best[r[0]][6]):
            best[r[0]] = r
    rows = [r for r in rows if r[3] != KIND["zip"] or best[r[0]] is r]
    rows.sort(key=lambda r: (r[0], -r[6], r[2], r[3], r[4]))
    dest.unlink(missing_ok=True)
    db = sqlite3.connect(dest)
    db.executescript("""PRAGMA page_size=4096; PRAGMA journal_mode=OFF;
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE town(key TEXT NOT NULL, n INTEGER NOT NULL, name TEXT NOT NULL, state TEXT NOT NULL, kind INTEGER NOT NULL,
          lat_e4 INTEGER NOT NULL, lon_e4 INTEGER NOT NULL, size INTEGER NOT NULL, radius_km INTEGER NOT NULL, PRIMARY KEY(key, n)) WITHOUT ROWID;""")
    # `name` is empty when it is the key with capitals, which saves a third of the file
    db.executemany("INSERT INTO town VALUES(?,?,?,?,?,?,?,?,?)", [
        (k, i, "" if name == k.title() else name, st, kind, round(la * 1e4), round(lo * 1e4), size, rad)
        for i, (k, name, st, kind, la, lo, size, rad) in enumerate(rows)])
    stamp = sqlite3.connect(f"file:{work / 'frag' / (slugs[0] + '.sqlite')}?mode=ro", uri=True).execute(
        "SELECT value FROM meta WHERE key = 'osm_timestamp'").fetchone()
    db.executemany("INSERT INTO meta VALUES(?,?)", [("format", "lowbridge-gazetteer"), ("version", "1"), ("osm_timestamp", stamp[0] if stamp else ""),
                   ("attribution", "(c) OpenStreetMap contributors (ODbL 1.0); National Address Database (U.S. DOT)")])
    db.commit()
    db.execute("VACUUM")
    db.close()
    kinds = Counter(r[3] for r in rows)
    print({k: kinds[v] for k, v in KIND.items()}, len(rows), "rows,", round(dest.stat().st_size / 1e6, 2), "MB")


if __name__ == "__main__":
    main()
