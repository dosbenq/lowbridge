"""WW-12 (#297): cut a search index into zoom 8 shards, measure them, and test search over a set of cached shards.

    python3 -I scripts/ww/search_shards.py cut   INDEX.search.sqlite OUT_DIR           # shards + sizes (raw, xz)
    python3 -I scripts/ww/search_shards.py eval  INDEX.search.sqlite SHARD_DIR QUERIES_DIR OUT.json

A shard is one Web Mercator tile at zoom 8 (about 0.5 x 0.4 degrees; 150 km wide at the equator, 110 km at NC's latitude). It is a
whole `lowbridge-search` file in today's schema (search.md v1.4): meta, place, poi_tag, overture_place, place_fts, brand_fts and, from a
v1.4 index, addr_street and addr_fts. Row ids are kept, so a result id means the same row in a shard and in the whole index. Each shard
adds meta keys `shard_zoom`, `shard_x`, `shard_y`. A place belongs to the tile that holds its point, and so does each house number: an
address street that crosses a tile edge is one row (same id) in each shard, with that shard's house numbers. The published US set is
built by scripts/ww/us_search.py.

eval is a PROXY for the app's ranking, not the Swift code: the real SearchIndex.swift (typo and split variants, brand step, category
lists) cannot run here. This ranks the same way on the whole index and on the shard set (name words as an FTS prefix match, then the
nearest to the focus first, exact name first), so it measures what the cut changes: which rows are present and which are near. The
real-code run is `app/Search` search-bench on the Mac, see results/ww/WW-12.md.
"""
import json, lzma, math, os, re, sqlite3, statistics, sys, time, unicodedata
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # python -I leaves the script folder off the path
from addr_points import pack, unpack

Z = int(os.environ.get("SHARD_ZOOM", "8"))


def tile(lat, lon, z=Z):
    n = 1 << z
    x = int((lon + 180) / 360 * n)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
    return min(max(x, 0), n - 1), min(max(y, 0), n - 1)


def words(s):
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFKD", s.casefold()).encode("ascii", "ignore").decode())


def cut(index, out):
    os.makedirs(out, exist_ok=True)
    src = sqlite3.connect(f"file:{index}?mode=ro", uri=True)
    cols = [c[1] for c in src.execute("PRAGMA table_info(place)")]
    has_ov = bool(src.execute("SELECT 1 FROM sqlite_master WHERE name='overture_place'").fetchone())
    meta = dict(src.execute("SELECT key, value FROM meta"))
    poi_cols = [c[1] for c in src.execute("PRAGMA table_info(poi_tag)")]
    brand_rows = {}
    # contentless brand_fts cannot be read back: rebuild its rows from poi_tag, as the builder did
    for i, nm, br in src.execute("SELECT p.id, p.name, t.brand FROM place p JOIN poi_tag t ON t.id = p.id WHERE t.brand != ''"):
        if not set(words(br)) <= set(words(nm)):
            brand_rows[i] = br
    groups = {}
    for row in src.execute("SELECT * FROM place"):
        d = dict(zip(cols, row))
        groups.setdefault(tile(d["lat_e7"] / 1e7, d["lon_e7"] / 1e7), []).append(row)
    addr = {}
    has_addr = bool(src.execute("SELECT 1 FROM sqlite_master WHERE name='addr_street'").fetchone())
    if has_addr:
        for i, nm, ctx, loc, a, b, blob in src.execute("SELECT * FROM addr_street"):
            parts = {}
            for p in unpack(a, b, blob):
                parts.setdefault(tile(p[1] / 1e5, p[2] / 1e5), []).append(p)
            for t, pts in parts.items():
                addr.setdefault(t, []).append((i, nm, ctx, loc, *pack(pts), len(pts)))
                groups.setdefault(t, [])
    stats = []
    for (x, y), rows in sorted(groups.items()):
        path = os.path.join(out, f"{Z}_{x}_{y}.search.sqlite")
        if os.path.exists(path):
            os.remove(path)
        db = sqlite3.connect(path)
        db.executescript("PRAGMA page_size=4096;")
        ddl = [r[0] for r in src.execute("SELECT sql FROM sqlite_master WHERE type='table' AND name IN ('meta','place','poi_tag','overture_place')")]
        for s in ddl:
            db.execute(s)
        ids = [r[0] for r in rows]
        db.executemany(f"INSERT INTO place VALUES({','.join('?' * len(cols))})", rows)
        for chunk in (ids[i:i + 500] for i in range(0, len(ids), 500)):
            q = ",".join(map(str, chunk))
            db.executemany(f"INSERT INTO poi_tag VALUES({','.join('?' * len(poi_cols))})", src.execute(f"SELECT * FROM poi_tag WHERE id IN ({q})").fetchall())
            if has_ov:
                db.executemany("INSERT INTO overture_place VALUES(?,?,?,?,?)", src.execute(f"SELECT * FROM overture_place WHERE id IN ({q})").fetchall())
        for stmt in ("CREATE INDEX poi_tag_amenity ON poi_tag(amenity)", "CREATE INDEX poi_tag_shop ON poi_tag(shop)",
                     "CREATE INDEX poi_tag_tourism ON poi_tag(tourism)"):
            try: db.execute(stmt)
            except sqlite3.OperationalError: pass
        db.execute("CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3')")
        db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", [(i, brand_rows[i]) for i in ids if i in brand_rows])
        db.execute("""CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
            tokenize='unicode61 remove_diacritics 2', prefix='2 3')""")
        db.execute("INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place")
        own = {"shard_zoom": str(Z), "shard_x": str(x), "shard_y": str(y)}
        if has_addr:
            a = addr.get((x, y), [])
            db.execute(src.execute("SELECT sql FROM sqlite_master WHERE name='addr_street'").fetchone()[0])
            db.execute(src.execute("SELECT sql FROM sqlite_master WHERE name='addr_fts'").fetchone()[0])
            db.executemany("INSERT INTO addr_street VALUES(?,?,?,?,?,?,?)", [r[:7] for r in a])
            db.execute("INSERT INTO addr_fts(addr_fts) VALUES('rebuild')")
            db.execute("INSERT INTO addr_fts(addr_fts) VALUES('optimize')")
            own |= {"address_points": str(sum(r[7] for r in a)), "address_streets": str(len(a))}
        db.executemany("INSERT INTO meta VALUES(?,?)", list((meta | own).items()))
        db.commit()
        db.execute("INSERT INTO place_fts(place_fts) VALUES('optimize')"); db.execute("INSERT INTO brand_fts(brand_fts) VALUES('optimize')")
        db.commit(); db.execute("VACUUM"); db.close()
        raw = os.path.getsize(path)
        with open(path, "rb") as f:
            xz = len(lzma.compress(f.read(), preset=6))
        stats.append({"x": x, "y": y, "rows": len(rows), "raw": raw, "xz": xz})
        print(f"{x}_{y} rows={len(rows)} raw={raw/1e6:.2f}MB xz={xz/1e6:.2f}MB", flush=True)
    json.dump(stats, open(os.path.join(out, "stats.json"), "w"))
    summary(stats, os.path.getsize(index))


def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, math.ceil(p / 100 * len(v)) - 1)]


def summary(stats, whole):
    raw = [s["raw"] / 1e6 for s in stats]; xz = [s["xz"] / 1e6 for s in stats]
    print(f"shards={len(stats)} rows={sum(s['rows'] for s in stats)} whole index {whole/1e6:.1f} MB; sum of shards raw {sum(raw):.1f} MB xz {sum(xz):.1f} MB")
    for n, v in (("raw", raw), ("xz", xz)):
        print(f"{n}: median {statistics.median(v):.2f} p95 {pct(v,95):.2f} largest {max(v):.2f} MB")


# ---- eval (proxy ranker) ----

def match_expr(ws):
    return " ".join(f'"{w}"' + ("*" if i == len(ws) - 1 else "") for i, w in enumerate(ws))


def search(dbs, text, focus, limit=6):
    """Rank over the open shard connections `dbs`: the typed words as an FTS prefix match on name+context; exact name first, then nearest."""
    ws = words(text)
    if not ws: return []
    m = match_expr(ws)
    lat0, lon0 = focus
    cos = math.cos(math.radians(lat0))
    seen, out = set(), []
    for db in dbs:
        for i, kind, name, ctx, la, lo, rank, ot, oid in db.execute(
                "SELECT p.id, p.kind, p.name, p.context, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id FROM place_fts f JOIN place p ON p.id = f.rowid "
                "WHERE place_fts MATCH ? ORDER BY bm25(place_fts, 10.0, 1.0) LIMIT 400", (f"name : ({m})",)).fetchall():
            if (ot, oid) in seen: continue
            seen.add((ot, oid))
            d = math.hypot((la / 1e7 - lat0) * 111.0, (lo / 1e7 - lon0) * 111.0 * cos)
            exact = words(name) == ws
            out.append((not exact, d, name, f"{ot}{oid}", kind))
    out.sort()
    return out[:limit]


def eval_cmd(index, shard_dir, qdir, outp):
    qs = json.load(open(os.path.join(qdir, "restaurant_queries.json")))
    foci = qs["foci"]
    items = [(q["text"], foci[q["focus"]], set(q["osm"] if isinstance(q["osm"], list) else [q["osm"]]), q["focus"]) for q in qs["queries"]]
    dq = json.load(open(os.path.join(qdir, "durham_queries.json")))
    items += [(q["text"], dq["focus"], {q["osm"]}, "durham") for q in dq["queries"]]
    items = [(t, (f["lat"], f["lon"]) if isinstance(f, dict) else f, o, fn) for t, f, o, fn in items]
    whole = sqlite3.connect(f"file:{index}?mode=ro", uri=True)
    have = {(r[0] + str(r[1])) for r in whole.execute("SELECT osm_type, osm_id FROM place WHERE osm_type != 'o'")}
    conns = {}
    def shard(x, y):
        p = os.path.join(shard_dir, f"{Z}_{x}_{y}.search.sqlite")
        if (x, y) not in conns: conns[(x, y)] = sqlite3.connect(f"file:{p}?mode=ro", uri=True) if os.path.exists(p) else None
        return conns[(x, y)]
    def ring(focus, r):
        x, y = tile(*focus)
        return [c for c in (shard(x + dx, y + dy) for dy in range(-r, r + 1) for dx in range(-r, r + 1)) if c]
    res = {"n": 0, "skipped_expected_not_in_index": 0, "whole": 0}
    lat = {k: [] for k in ("whole", "1", "4", "9")}
    hit = {k: 0 for k in lat}
    ranks = {k: [] for k in lat}
    rows = []
    for text, focus, exp, fname in items:
        if not (exp & have):
            res["skipped_expected_not_in_index"] += 1; continue
        res["n"] += 1
        row = {"q": text, "focus": fname}
        x, y = tile(*focus)
        fx = (focus[1] + 180) / 360 * 256 - x; fy = ((1 - math.asinh(math.tan(math.radians(focus[0]))) / math.pi) / 2 * 256) - y
        sx = x + (1 if fx >= .5 else -1); sy = y + (1 if fy >= .5 else -1)       # the nearest-corner 2x2 block
        sets4 = [shard(*t) for t in {(x, y), (sx, y), (x, sy), (sx, sy)}]
        for k, dbs in (("whole", [whole]), ("1", [shard(x, y)]), ("4", [c for c in sets4 if c]), ("9", ring(focus, 1))):
            t0 = time.perf_counter()
            r = search(dbs, text, focus)
            lat[k].append((time.perf_counter() - t0) * 1000)
            top5 = [c[3] for c in r[:5]]
            pos = next((i + 1 for i, c in enumerate(top5) if c in exp), 0)
            hit[k] += bool(pos); ranks[k].append(pos); row[k] = pos
        rows.append(row)
    n = res["n"]
    out = {"queries": n, "skipped_expected_not_in_index": res["skipped_expected_not_in_index"], "top5_hits": hit,
           "recall": {k: round(hit[k] / n, 4) for k in hit},
           "same_rank_as_whole": {k: sum(1 for r in rows if r[k] == r["whole"]) for k in ("1", "4", "9")},
           "worse_than_whole": {k: [(r["q"], r["whole"], r[k]) for r in rows if (r[k] == 0 and r["whole"]) or (r[k] and r["whole"] and r[k] > r["whole"])] for k in ("1", "4", "9")},
           "latency_ms_median_p95": {k: (round(statistics.median(v), 2), round(pct(v, 95), 2)) for k, v in lat.items()}}
    json.dump(out, open(outp, "w"), indent=1)
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    if sys.argv[1] == "cut": cut(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == "eval": eval_cmd(*sys.argv[2:6])
    else: sys.exit(__doc__)
