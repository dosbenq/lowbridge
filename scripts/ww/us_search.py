"""Search shards for the whole US: search 1.4 (docs/interfaces/search.md), cut by area. Numbers and method: results/ww/us-search.md.

  uv run --with osmium --with duckdb --with shapely --with numpy python scripts/ww/us_search.py states  WORK [slug,slug]   # per state, resumable
  uv run python scripts/ww/us_search.py shards  WORK OUT [slug,slug]     # fragments of those states -> OUT/shards/z/x/y.search.sqlite.xz + OUT/shards.json
  uv run python scripts/ww/us_search.py join    OUT JOINED.sqlite [w,s,e,n]   # the shards (in a box) back into one file, for search-bench
  uv run --with pmtiles python scripts/ww/us_search.py pack OUT PACK     # one PMTiles file plus manifest.json and the licence files

`states` does one state at a time: download the Geofabrik extract and the Overture places and addresses (the next state downloads while
this one builds), run the search 1.4 builders unchanged (build_search_index.py, clip_index.py, lb084/merge_overture.py,
searchq/add_overture.py), cut the result into WORK/frag/<slug>.sqlite (rows without a full-text index, one compressed blob per zoom 8 tile) and delete the rest.
A state is done when WORK/frag/<slug>.json exists. KEEP_INDEX=slug,slug keeps those states' whole 1.4 files in WORK/state/.

`shards` puts the rows of every state back together by zoom 8 tile, so a tile on a state line has both states, and splits any tile whose
file is over CAP bytes into its four children, down to MAX_ZOOM. Each shard is a complete `lowbridge-search` 1.4 file. place.id and
addr_street.id are unique across the whole set, so an app can search several shards and merge the results by id.
"""
import json
import lzma
import os
import pickle
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
import zlib
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parent
sys.path.insert(0, str(HERE))
from addr_points import pack, unpack  # noqa: E402
from search_shards import tile, words  # noqa: E402

DATE = "261215"                    # the Geofabrik extracts of the US graph cells (cells/us-20261215-v1)
RELEASE = "2026-11-18.0"           # the Overture release of the North Carolina search 1.4 index
URL = "https://download.geofabrik.de/north-america/us/{s}-{d}.osm.pbf"
# Overture place records are kept only when every source record is under one of these. Addresses: add_overture.LICENCES.
PLACE_LICENCES = ("CDLA-Permissive-2.0", "Apache-2.0", "CC0-1.0")
STATES = {
    "north-carolina": "NC", "new-york": "NY", "alabama": "AL", "alaska": "AK", "arizona": "AZ", "arkansas": "AR", "california": "CA",
    "colorado": "CO", "connecticut": "CT", "delaware": "DE", "district-of-columbia": "DC", "florida": "FL", "georgia": "GA", "hawaii": "HI",
    "idaho": "ID", "illinois": "IL", "indiana": "IN", "iowa": "IA", "kansas": "KS", "kentucky": "KY", "louisiana": "LA", "maine": "ME",
    "maryland": "MD", "massachusetts": "MA", "michigan": "MI", "minnesota": "MN", "mississippi": "MS", "missouri": "MO", "montana": "MT",
    "nebraska": "NE", "nevada": "NV", "new-hampshire": "NH", "new-jersey": "NJ", "new-mexico": "NM", "north-dakota": "ND", "ohio": "OH",
    "oklahoma": "OK", "oregon": "OR", "pennsylvania": "PA", "rhode-island": "RI", "south-carolina": "SC", "south-dakota": "SD",
    "tennessee": "TN", "texas": "TX", "utah": "UT", "vermont": "VT", "virginia": "VA", "washington": "WA", "west-virginia": "WV",
    "wisconsin": "WI", "wyoming": "WY",
}
MIN_FREE_GB = 25.5
CAP = 16_000_000
MIN_ZOOM, MAX_ZOOM = 8, 13


def log(msg):
    print(time.strftime("%m-%d %H:%M:%S"), msg, flush=True)


def free_gb(path):
    return shutil.disk_usage(path).free / 1e9


# ---------------------------------------------------------------- 1. one state


def fetch(slug, dl):
    """Everything a state needs from the network, into dl/<slug>/. Safe to call again."""
    d = dl / slug
    if (d / "fetched.json").exists():
        return
    while free_gb(dl) < MIN_FREE_GB + 2.5:
        log(f"{slug}: waiting for disk ({free_gb(dl):.1f} GB free)")
        time.sleep(120)
    d.mkdir(parents=True, exist_ok=True)
    t0, code = time.time(), STATES[slug]
    pbf = d / "extract.osm.pbf"
    if not pbf.exists():
        cmd = ["curl", "-sSfL", "--retry", "8", "--retry-all-errors", "--retry-delay", "15", "--speed-limit", "2000", "--speed-time", "120",
               "-C", "-", "-o", str(d / "extract.part"), URL.format(s=slug, d=DATE)]
        for _ in range(6):
            if subprocess.run(cmd).returncode == 0:
                (d / "extract.part").rename(pbf)
                break
            time.sleep(30)
        else:
            raise RuntimeError(f"{slug}: extract download failed")
    for attempt in range(4):
        r = subprocess.run([sys.executable, "-I", str(SCRIPTS / "searchq" / "fetch_overture.py"), code, slug, str(d), RELEASE],
                           capture_output=True, text=True)
        if r.returncode == 0:
            break
        time.sleep(60)
    else:
        raise RuntimeError(f"{slug}: Overture fetch failed\n{r.stderr[-2000:]}")
    import duckdb
    con = duckdb.connect()
    con.execute("INSTALL httpfs; LOAD httpfs; INSTALL spatial; LOAD spatial; SET s3_region='us-west-2'; SET memory_limit='2GB';")
    # OSM rows are clipped to land plus territorial water, so piers and islands stay and the extract's overlap with the next state goes
    wkt = con.sql(f"""SELECT ST_AsText(ST_Union_Agg(geometry))
        FROM read_parquet('s3://overturemaps-us-west-2/release/{RELEASE}/theme=divisions/type=division_area/*', hive_partitioning=1)
        WHERE country = 'US' AND region = 'US-{code}' AND subtype = 'region' AND class IN ('land', 'maritime')""").fetchall()[0][0]
    if not wkt:
        raise RuntimeError(f"{slug}: no state polygon")
    (d / "state.wkt").write_text(wkt)
    info = {"download_s": round(time.time() - t0), "extract_bytes": pbf.stat().st_size,
            "overture_bytes": sum(f.stat().st_size for f in d.glob("*.parquet"))}
    (d / "fetched.json").write_text(json.dumps(info))
    log(f"{slug}: fetched {info}")


def filter_places(src, dst):
    """Keep the place records whose every source licence we may republish. Returns {licence list: records dropped}."""
    import duckdb
    con = duckdb.connect()
    con.execute("SET memory_limit='2GB'")
    ok = "[" + ",".join(f"'{x}'" for x in PLACE_LICENCES) + "]"
    keep = f"len(licenses) > 0 AND len(list_filter(licenses, lambda l: l IS NULL OR NOT list_contains({ok}, l))) = 0"
    dropped = con.sql(f"SELECT CAST(list_sort(list_distinct(licenses)) AS VARCHAR), count(*) FROM '{src}' WHERE NOT coalesce({keep}, false) GROUP BY 1").fetchall()
    con.execute(f"COPY (SELECT * FROM '{src}' WHERE {keep}) TO '{dst}' (FORMAT parquet, COMPRESSION zstd)")
    return {str(k): n for k, n in dropped}


def address_mix(path):
    import duckdb
    return [[d, l, n] for d, l, n in duckdb.sql(f"SELECT dataset, license, count(*) FROM '{path}' GROUP BY 1, 2 ORDER BY 3 DESC").fetchall()]


def run(cmd, logf):
    with open(logf, "a") as f:
        r = subprocess.run(["/usr/bin/time", "-l", *map(str, cmd)], stdout=f, stderr=f)
    if r.returncode:
        raise RuntimeError(f"{' '.join(map(str, cmd[:4]))} failed, see {logf}")


def build(slug, work):
    d = work / "dl" / slug
    info = json.loads((d / "fetched.json").read_text())
    while free_gb(work) < MIN_FREE_GB + 4 * info["extract_bytes"] / 1e9:      # room for the whole-state files while they exist
        log(f"{slug}: waiting for disk to build ({free_gb(work):.1f} GB free)")
        time.sleep(120)
    logf = work / "logs" / f"{slug}.log"
    logf.write_text("")
    t0 = time.time()
    osm, clipped, v13, v14 = d / "osm.search.sqlite", d / "clipped.search.sqlite", d / "v13.search.sqlite", d / "v14.search.sqlite"
    py = [sys.executable, "-I"]
    places = d / "places.parquet"
    places.unlink(missing_ok=True)
    info["places_dropped_by_licence"] = filter_places(d / f"overture_places_{slug}.parquet", places)
    addresses = d / f"overture_addresses_{slug}.parquet"
    info["address_sources"] = address_mix(addresses)
    steps = {}

    def step(name, cmd):
        t = time.time()
        run(cmd, logf)
        steps[name] = round(time.time() - t)

    step("osm", [*py, SCRIPTS / "build_search_index.py", d / "extract.osm.pbf", osm, slug])
    step("clip", [*py, HERE / "clip_index.py", osm, d / "state.wkt", clipped])
    osm.unlink()
    step("v13", [*py, SCRIPTS / "lb084" / "merge_overture.py", places, places, clipped, v13, RELEASE])
    clipped.unlink()
    step("v14", [*py, SCRIPTS / "searchq" / "add_overture.py", v13, v14, places, addresses, RELEASE])
    v13.unlink()
    t = time.time()
    info["counts"] = cut_fragment(v14, work / "frag" / f"{slug}.sqlite")
    steps["cut"] = round(time.time() - t)
    info["index_bytes"] = v14.stat().st_size
    info["steps_s"], info["build_s"] = steps, round(time.time() - t0)
    info["peak_rss_gb"] = round(max((int(x) for x in re.findall(r"(\d+)\s+maximum resident set size", logf.read_text())), default=0) / 1e9, 2)
    if slug in os.environ.get("KEEP_INDEX", "").split(","):
        (work / "state").mkdir(exist_ok=True)
        v14.rename(work / "state" / f"{slug}.search.sqlite")
    shutil.rmtree(d)
    (work / "frag" / f"{slug}.json").write_text(json.dumps(info, indent=1))
    log(f"{slug}: done in {info['build_s']} s {steps}, index {info['index_bytes'] / 1e6:.0f} MB, {info['counts']}, "
        f"peak {info['peak_rss_gb']} GB, {free_gb(work):.1f} GB free")


def key8(lat, lon):
    x, y = tile(lat, lon, MIN_ZOOM)
    return x << MIN_ZOOM | y


def cut_fragment(index, out):
    """A state's 1.4 file -> its rows without any full-text index, keyed by zoom 8 tile; house numbers go to the tile of their point."""
    tmp = out.with_suffix(".part")
    tmp.unlink(missing_ok=True)
    db = sqlite3.connect(tmp)
    db.executescript("""PRAGMA journal_mode=OFF;
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE place(t INTEGER, kind INTEGER, name TEXT, context TEXT, detail TEXT, lat_e7 INTEGER, lon_e7 INTEGER, rank INTEGER,
          osm_type TEXT, osm_id INTEGER, source TEXT, amenity TEXT, shop TEXT, cuisine TEXT, brand TEXT, brand_wikidata TEXT, tourism TEXT,
          gers_id TEXT, datasets TEXT, licenses TEXT, oname TEXT);
        CREATE TABLE addr(t INTEGER, name TEXT, context TEXT, locality TEXT, lat_e5 INTEGER, lon_e5 INTEGER, points BLOB);""")
    db.execute("ATTACH ? AS src", (str(index),))
    db.create_function("key8", 2, lambda a, b: key8(a / 1e7, b / 1e7), deterministic=True)
    db.execute("INSERT INTO meta SELECT key, value FROM src.meta")
    db.execute("""INSERT INTO place SELECT key8(p.lat_e7, p.lon_e7), p.kind, p.name, p.context, p.detail, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id,
        p.source, t.amenity, t.shop, t.cuisine, t.brand, t.brand_wikidata, t.tourism, o.gers_id, o.datasets, o.licenses, o.name
        FROM src.place p LEFT JOIN src.poi_tag t ON t.id = p.id LEFT JOIN src.overture_place o ON o.id = p.id ORDER BY p.id""")
    n = {"places": db.execute("SELECT count(*) FROM place").fetchone()[0],
         "osm_addresses": db.execute("SELECT count(*) FROM place WHERE kind = 0").fetchone()[0],
         "overture_places": db.execute("SELECT count(*) FROM place WHERE source = 'overture'").fetchone()[0],
         "address_points": 0}

    def rows():
        for _, nm, ctx, loc, a, b, blob in db.execute("SELECT * FROM src.addr_street ORDER BY id"):
            parts = {}
            for p in unpack(a, b, blob):
                n["address_points"] += 1
                parts.setdefault(key8(p[1] / 1e5, p[2] / 1e5), []).append(p)
            for t, pts in parts.items():
                yield (t, nm, ctx, loc, *pack(pts))

    db.cursor().executemany("INSERT INTO addr VALUES(?,?,?,?,?,?,?)", rows())
    db.executescript("CREATE INDEX place_t ON place(t); CREATE INDEX addr_t ON addr(t);")
    db.commit()
    db.close()
    pack_fragment(tmp, out)
    return n


def pack_fragment(src, out):
    """Rows keyed by tile -> one zlib blob per tile and table: a third of the size, and the whole US has to fit on disk at once."""
    a = sqlite3.connect(src)
    part = out.with_suffix(".packing")
    part.unlink(missing_ok=True)
    b = sqlite3.connect(part)
    b.executescript("""PRAGMA journal_mode=OFF; CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE place(t INTEGER PRIMARY KEY, rows BLOB NOT NULL); CREATE TABLE addr(t INTEGER PRIMARY KEY, rows BLOB NOT NULL);""")
    b.executemany("INSERT INTO meta VALUES(?,?)", a.execute("SELECT key, value FROM meta").fetchall())
    for table in ("place", "addr"):
        for (t,) in a.execute(f"SELECT DISTINCT t FROM {table}").fetchall():
            rows = [r[1:] for r in a.execute(f"SELECT * FROM {table} WHERE t = ? ORDER BY rowid", (t,))]
            b.execute(f"INSERT INTO {table} VALUES(?,?)", (t, zlib.compress(pickle.dumps(rows, protocol=4), 6)))
    b.commit()
    a.close()
    b.close()
    src.unlink()
    part.rename(out)


def rows_of(db, table, t):
    r = db.execute(f"SELECT rows FROM {table} WHERE t = ?", (t,)).fetchone()
    return pickle.loads(zlib.decompress(r[0])) if r else []


def cmd_states(work, slugs):
    work = Path(work).resolve()
    for p in ("dl", "frag", "logs"):
        (work / p).mkdir(parents=True, exist_ok=True)
    todo = [s for s in slugs if not (work / "frag" / f"{s}.json").exists()]
    log(f"{len(slugs) - len(todo)} states done, {len(todo)} to build")
    failed = []
    with ThreadPoolExecutor(1) as ex:       # one state downloading ahead of the one building
        futs = {}
        for i, s in enumerate(todo):
            for nxt in todo[i:i + 2]:
                if nxt not in futs:
                    futs[nxt] = ex.submit(fetch, nxt, work / "dl")
            try:
                futs[s].result()
                if i + 1 < len(todo) and todo[i + 1] not in futs:
                    futs[todo[i + 1]] = ex.submit(fetch, todo[i + 1], work / "dl")
                build(s, work)
            except Exception as e:  # noqa: BLE001  (go on with the other states; report at the end)
                log(f"{s}: FAILED {type(e).__name__}: {e}")
                failed.append(s)
    if failed:
        raise SystemExit(f"failed: {' '.join(failed)}")
    log("states done")


# ---------------------------------------------------------------- 2. shards

LICENCE_META = {
    "license": "ODbL-1.0",
    "license_url": "https://opendatacommons.org/licenses/odbl/1-0/",
    "attribution": "Search data (c) OpenStreetMap contributors (ODbL 1.0); places (c) Overture Maps Foundation (CDLA-Permissive-2.0), including "
                   "Foursquare data (Apache-2.0) and AllThePlaces data (CC0-1.0); addresses include the National Address Database (U.S. DOT and "
                   "contributing states). Licence texts and notices: LICENSES.txt next to search.pmtiles.",
}


def write_shard(path, z, x, y, places, addrs, meta, ids):
    """places: (state, fragment row without t); addrs: (state, name, context, locality, [points]). Ids continue from `ids`."""
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    db.executescript("""PRAGMA page_size=4096; PRAGMA journal_mode=OFF;
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL,
      detail TEXT NOT NULL, lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL,
      osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL, source TEXT NOT NULL DEFAULT 'osm');
    CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL,
      brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
    CREATE TABLE overture_place(id INTEGER PRIMARY KEY, gers_id TEXT NOT NULL, datasets TEXT NOT NULL, licenses TEXT NOT NULL, name TEXT NOT NULL);
    CREATE INDEX poi_tag_amenity ON poi_tag(amenity);
    CREATE INDEX poi_tag_shop ON poi_tag(shop);
    CREATE INDEX poi_tag_tourism ON poi_tag(tourism);
    CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
      tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    CREATE TABLE addr_street(id INTEGER PRIMARY KEY, name TEXT NOT NULL, context TEXT NOT NULL, locality TEXT NOT NULL,
      lat_e5 INTEGER NOT NULL, lon_e5 INTEGER NOT NULL, points BLOB NOT NULL);
    CREATE VIRTUAL TABLE addr_fts USING fts5(name, context, locality, content='addr_street', content_rowid='id',
      tokenize='unicode61 remove_diacritics 2', prefix='2 3');""")
    p_rows, tags, ov, brands, seen = [], [], [], [], set()
    by_state = Counter()
    i = ids["place"]
    for state, r in places:
        kind, name, ctx, detail, la, lo, rank, ot, oid, source = r[:10]
        k = (kind, ot, oid)
        if k in seen:          # a feature on a state line that both extracts kept
            continue
        seen.add(k)
        i += 1
        by_state[state] += 1
        p_rows.append((i, *r[:10]))
        if r[10] is not None:
            tags.append((i, *r[10:16]))
            brand = r[13]
            if brand and not set(words(brand)) <= set(words(name)):
                brands.append((i, brand))
        if r[16] is not None:
            ov.append((i, *r[16:20]))
    a_rows, j, n_points = [], ids["addr"], 0
    for state, name, ctx, loc, pts in addrs:
        j += 1
        n_points += len(pts)
        by_state[state] += len(pts)
        a_rows.append((j, name, ctx, loc, *pack(pts)))
    db.executemany(f"INSERT INTO place VALUES({','.join('?' * 11)})", p_rows)
    db.executemany(f"INSERT INTO poi_tag VALUES({','.join('?' * 7)})", tags)
    db.executemany("INSERT INTO overture_place VALUES(?,?,?,?,?)", ov)
    db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", brands)
    db.executemany("INSERT INTO addr_street VALUES(?,?,?,?,?,?,?)", a_rows)
    for t in ("place_fts", "addr_fts"):
        db.execute(f"INSERT INTO {t}({t}) VALUES('rebuild')")
    for t in ("place_fts", "brand_fts", "addr_fts"):
        db.execute(f"INSERT INTO {t}({t}) VALUES('optimize')")
    states = sorted(by_state, key=lambda s: (-by_state[s], s))
    srcs = sorted({x for s in states for x in meta[s].get("address_sources", "").split("; ") if x})
    stamps = [meta[s].get("osm_timestamp", "") for s in states]
    db.executemany("INSERT INTO meta VALUES(?,?)", list(({
        "format": "lowbridge-search", "version": "1", "version_minor": "4",
        # the app drops a typed ", NC" only when `region` is that state's slug: the state with the most rows here
        "region": states[0], "states": ",".join(states), "osm_timestamp": max(stamps), "built_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "overture_release": RELEASE, "overture_license": meta[states[0]].get("overture_license", ""),
        "overture_places": str(sum(1 for r in p_rows if r[10] == "overture")),
        "address_points": str(n_points), "address_streets": str(len(a_rows)), "address_sources": "; ".join(srcs),
        "shard_zoom": str(z), "shard_x": str(x), "shard_y": str(y),
    } | LICENCE_META).items()))
    db.commit()
    db.execute("VACUUM")
    db.close()
    return {"states": states, "places": len(p_rows), "address_points": n_points, "raw": path.stat().st_size}, {"place": i, "addr": j}


def cmd_shards(work, out, slugs):
    import hashlib
    work, out = Path(work), Path(out)
    shutil.rmtree(out / "shards", ignore_errors=True)
    (out / "shards").mkdir(parents=True)
    frags = {s: sqlite3.connect(f"file:{work / 'frag' / (s + '.sqlite')}?mode=ro", uri=True) for s in sorted(slugs)}
    meta = {s: dict(db.execute("SELECT key, value FROM meta")) for s, db in frags.items()}
    keys = sorted({t for db in frags.values() for (t,) in db.execute("SELECT DISTINCT t FROM place UNION SELECT DISTINCT t FROM addr")})
    ids, done, t0 = {"place": 0, "addr": 0}, [], time.time()
    tmp = out / "shard.tmp.sqlite"

    def emit(z, x, y, places, addrs):
        nonlocal ids
        if not places and not addrs:
            return
        estimate = 150 * len(places) + sum(110 + 7 * len(a[4]) for a in addrs)
        if z == MAX_ZOOM or estimate < 1.6 * CAP:
            info, after = write_shard(tmp, z, x, y, places, addrs, meta, ids)
            if info["raw"] <= CAP or z == MAX_ZOOM:
                ids = after
                raw = tmp.read_bytes()
                packed = lzma.compress(raw, preset=6)
                p = out / "shards" / str(z) / str(x) / f"{y}.search.sqlite.xz"
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(packed)
                done.append({"z": z, "x": x, "y": y, "size": len(packed), "sha256": hashlib.sha256(packed).hexdigest(),
                             "raw_sha256": hashlib.sha256(raw).hexdigest(), **info})
                tmp.unlink()
                return
        kids_p, kids_a = {}, {}
        for pl in places:
            kids_p.setdefault(tile(pl[1][4] / 1e7, pl[1][5] / 1e7, z + 1), []).append(pl)
        for state, name, ctx, loc, pts in addrs:
            parts = {}
            for p in pts:
                parts.setdefault(tile(p[1] / 1e5, p[2] / 1e5, z + 1), []).append(p)
            for k, v in parts.items():
                kids_a.setdefault(k, []).append((state, name, ctx, loc, v))
        for k in sorted(kids_p.keys() | kids_a.keys()):
            emit(z + 1, *k, kids_p.pop(k, []), kids_a.pop(k, []))

    for n, t in enumerate(keys, 1):
        places, addrs = [], []
        for s, db in frags.items():
            places += [(s, r) for r in rows_of(db, "place", t)]
            addrs += [(s, nm, ctx, loc, unpack(a, b, blob)) for nm, ctx, loc, a, b, blob in rows_of(db, "addr", t)]
        emit(MIN_ZOOM, t >> MIN_ZOOM, t & ((1 << MIN_ZOOM) - 1), places, addrs)
        del places, addrs
        if n % 25 == 0 or n == len(keys):
            log(f"{n}/{len(keys)} zoom 8 tiles, {len(done)} shards, {sum(d['size'] for d in done) / 1e9:.2f} GB xz, {time.time() - t0:.0f} s")
    states = {s: json.loads((work / "frag" / f"{s}.json").read_text()) for s in frags}
    (out / "shards.json").write_text(json.dumps({"cap": CAP, "min_zoom": MIN_ZOOM, "max_zoom": MAX_ZOOM, "states": states, "shards": done}))


# ---------------------------------------------------------------- 3. join (for tests with search-bench, which opens one file)


def cmd_join(out, dest, box=None):
    out, dest = Path(out), Path(dest)
    index = json.loads((out / "shards.json").read_text())["shards"]
    if box:
        import math
        w, s, e, n = box

        def hit(c):
            k = 1 << c["z"]
            lat = lambda y: math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / k))))
            return c["x"] / k * 360 - 180 <= e and (c["x"] + 1) / k * 360 - 180 >= w and lat(c["y"] + 1) <= n and lat(c["y"]) >= s
        index = [c for c in index if hit(c)]
    dest.unlink(missing_ok=True)
    tmp = dest.with_suffix(".shard")
    db = None
    states = Counter()
    for c in index:
        tmp.write_bytes(lzma.decompress((out / "shards" / str(c["z"]) / str(c["x"]) / f"{c['y']}.search.sqlite.xz").read_bytes()))
        states[c["states"][0]] += c["places"] + c["address_points"]
        if db is None:
            shutil.copyfile(tmp, dest)
            db = sqlite3.connect(dest)
            db.execute("PRAGMA journal_mode=OFF")
            continue
        db.execute("ATTACH ? AS s", (str(tmp),))
        for t in ("place", "poi_tag", "overture_place", "addr_street"):
            db.execute(f"INSERT INTO {t} SELECT * FROM s.{t}")
        db.commit()
        db.execute("DETACH s")
    tmp.unlink()
    db.execute("DROP TABLE brand_fts")
    db.execute("CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3')")
    db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", [(i, b) for i, nm, b in db.execute(
        "SELECT p.id, p.name, t.brand FROM place p JOIN poi_tag t ON t.id = p.id WHERE t.brand != ''") if not set(words(b)) <= set(words(nm))])
    for t in ("place_fts", "addr_fts"):
        db.execute(f"INSERT INTO {t}({t}) VALUES('rebuild')")
    for t in ("place_fts", "brand_fts", "addr_fts"):
        db.execute(f"INSERT INTO {t}({t}) VALUES('optimize')")
    db.execute("UPDATE meta SET value = ? WHERE key = 'region'", (states.most_common(1)[0][0],))
    db.commit()
    db.execute("VACUUM")
    print(f"{dest}: {len(index)} shards, {db.execute('SELECT count(*) FROM place').fetchone()[0]} places, {dest.stat().st_size / 1e6:.1f} MB")
    db.close()


# ---------------------------------------------------------------- 4. pack


def cmd_pack(out, dest):
    import hashlib
    from pmtiles.tile import Compression, TileType, zxy_to_tileid
    from pmtiles.writer import Writer
    out, dest = Path(out), Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    info = json.loads((out / "shards.json").read_text())
    shards = sorted(info["shards"], key=lambda c: zxy_to_tileid(c["z"], c["x"], c["y"]))
    arc = dest / "search.pmtiles"
    with open(arc, "wb") as f:
        w = Writer(f)
        for c in shards:
            w.write_tile(zxy_to_tileid(c["z"], c["x"], c["y"]), (out / "shards" / str(c["z"]) / str(c["x"]) / f"{c['y']}.search.sqlite.xz").read_bytes())
        w.finalize({"tile_type": TileType.UNKNOWN, "tile_compression": Compression.NONE, "min_zoom": info["min_zoom"], "max_zoom": info["max_zoom"],
                    "min_lon_e7": -1800000000, "min_lat_e7": -850000000, "max_lon_e7": 1800000000, "max_lat_e7": 850000000,
                    "center_zoom": info["min_zoom"], "center_lon_e7": 0, "center_lat_e7": 0},
                   {"format": "lowbridge-search-shards", "format_major": 1, "search_version": "1.4", **LICENCE_META})
    h = hashlib.sha256()
    with open(arc, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            h.update(chunk)
    lic = dest / "LICENSES.txt"
    shutil.copyfile(HERE / "us_search_LICENSES.txt", lic)
    files = [{"name": p.name, "size": p.stat().st_size, "sha256": h.hexdigest() if p == arc else hashlib.sha256(p.read_bytes()).hexdigest()}
             for p in (arc, lic) if p.exists()]
    states = {s: {"address_points": v["counts"]["address_points"], "osm_addresses": v["counts"]["osm_addresses"], "places": v["counts"]["places"],
                  "overture_places": v["counts"]["overture_places"], "address_sources": v["address_sources"],
                  "places_dropped_by_licence": v["places_dropped_by_licence"]} for s, v in info["states"].items()}
    manifest = {"format": "lowbridge-search-shards", "format_major": 1, "search_version": "1.4", "osm_extracts": f"Geofabrik {DATE}",
                "overture_release": RELEASE, **LICENCE_META, "shard_encoding": "xz of one lowbridge-search SQLite file",
                "min_zoom": info["min_zoom"], "max_zoom": info["max_zoom"], "files": files, "states": states,
                "shards": [{k: c[k] for k in ("z", "x", "y", "size", "sha256", "raw", "raw_sha256", "states", "places", "address_points")} for c in shards]}
    (dest / "manifest.json").write_text(json.dumps(manifest, separators=(",", ":")))
    print(f"{arc}: {len(shards)} shards, {arc.stat().st_size / 1e9:.2f} GB; manifest {(dest / 'manifest.json').stat().st_size / 1e6:.2f} MB")


if __name__ == "__main__":
    cmd, a = sys.argv[1], sys.argv[2:]
    if cmd == "states":
        cmd_states(a[0], a[1].split(",") if len(a) > 1 else list(STATES))
    elif cmd == "shards":
        cmd_shards(a[0], a[1], a[2].split(",") if len(a) > 2 else list(STATES))
    elif cmd == "join":
        cmd_join(a[0], a[1], [float(v) for v in a[2].split(",")] if len(a) > 2 else None)
    elif cmd == "pack":
        cmd_pack(a[0], a[1])
    else:
        sys.exit(__doc__)
