"""Address layers: more house numbers for search, one file per source, looked up next to the search shards and never merged into them.

  uv run --with duckdb python scripts/ww/address_layers.py fetch WORK            # Overture addresses of the sources in the catalogue -> WORK/src/<slug>.parquet
  uv run --with duckdb --with pmtiles python scripts/ww/address_layers.py build WORK [slug,slug]     # -> WORK/pack/<slug>-<hash>.pmtiles and WORK/built/<slug>.json
  uv run python scripts/ww/address_layers.py manifest WORK                       # -> WORK/pack/manifest.json and LICENSES.txt, of what is built and not off
  uv run --with pmtiles python scripts/ww/address_layers.py verify WORK          # every shard of every file read back and checked

The catalogue is app/Search/Sources/LowbridgeSearch/address-sources.json: which sources, their credit line, their terms, and why others are left out.
Each file is a PMTiles of search 1.4 shards that hold only address points (scripts/ww/us_search.py `write_shard`), with the source's id, credit and licence in every shard's
`meta`, so an address can always be traced to its source. A file's name carries its hash, and the manifest lists the files: a source is removed by a new manifest without it.
Contract: docs/interfaces/search.md, "Address layers".
"""
import hashlib
import json
import lzma
import sqlite3
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "searchq")]
import add_overture as ao  # noqa: E402
import us_search as us  # noqa: E402
from addr_points import unpack  # noqa: E402

CATALOGUE = HERE.parents[1] / "app/Search/Sources/LowbridgeSearch/address-sources.json"
# addr_street ids: the search shards use 1 to 4.1 million; a source has the block BASE + n * BLOCK. The app packs an id into 26 bits (SmartSearch.swift).
BOX = {"FL": (-87.7, 24.3, -79.8, 31.1), "MA": (-73.6, 41.1, -69.8, 42.95), "MI": (-90.5, 41.6, -82.3, 48.4), "MN": (-97.3, 43.4, -89.4, 49.5),
       "MS": (-91.7, 30.1, -88.0, 35.1), "NV": (-120.1, 35.0, -114.0, 42.1), "OR": (-124.7, 41.9, -116.4, 46.4)}    # west, south, east, north: which files to read
BASE, BLOCK, LIMIT = 6_000_000, 600_000, 1 << 26


def catalogue():
    c = json.loads(CATALOGUE.read_text())
    assert [s["n"] for s in c["sources"]] == list(range(len(c["sources"]))), "n must be the position"
    return c


def fetch(work):
    import duckdb
    c, src = catalogue(), Path(work) / "src"
    src.mkdir(parents=True, exist_ok=True)
    want = {s["id"]: s["slug"] for s in c["sources"] if not s.get("off")}
    con = duckdb.connect()
    con.execute("INSTALL httpfs; LOAD httpfs; SET s3_region='us-west-2'; SET memory_limit='3GB'; SET preserve_insertion_order=false")
    for st in sorted({s["state"] for s in c["sources"]}):
        ids = [i for i, slug in want.items() if i.startswith(f"us/{st.lower()}/") and not (src / f"{slug}.parquet").exists()]
        if not ids:
            continue
        w, so, e, no = BOX[st]
        names = ",".join(f"'{i}'" for i in ids)
        con.execute(f"""CREATE OR REPLACE TEMP TABLE a AS SELECT number, street, postcode, postal_city, address_levels[2].value AS locality,
            round((bbox.xmin + bbox.xmax) / 2, 6) AS lon, round((bbox.ymin + bbox.ymax) / 2, 6) AS lat, sources[1].dataset AS dataset, sources[1].license AS license
            FROM read_parquet('s3://overturemaps-us-west-2/release/{c['overture_release']}/theme=addresses/type=address/*', hive_partitioning=1)
            WHERE bbox.xmin BETWEEN {w} AND {e} AND bbox.ymin BETWEEN {so} AND {no} AND country = 'US' AND address_levels[1].value = '{st}' AND sources[1].dataset IN ({names})""")
        for i in ids:
            con.execute(f"COPY (SELECT * FROM a WHERE dataset = '{i}' ORDER BY street, postcode, postal_city, number, lat, lon) TO '{src / want[i]}.parquet' (FORMAT parquet, COMPRESSION zstd)")
            us.log(f"{i}: {con.execute('SELECT count(*) FROM a WHERE dataset = ?', [i]).fetchone()[0]} rows")


def streets(rows, state):
    db = sqlite3.connect(":memory:")
    ao.add_addresses(db, rows, state)
    return [(name, ctx, loc, unpack(a, b, blob)) for name, ctx, loc, a, b, blob in
            db.execute("SELECT name, context, locality, lat_e5, lon_e5, points FROM addr_street ORDER BY id")]


def shards(rows, s, tmp):
    """Address-only shards of one source: zoom 8 tiles, split like the search shards."""
    slug = next(k for k, v in us.STATES.items() if v == s["state"])
    meta = {slug: {"osm_timestamp": "", "address_sources": f"{s['id']} ({s['licence']})"}}
    first = BASE + s["n"] * BLOCK
    ids, out = {"place": 0, "addr": first}, []

    def emit(z, x, y, addrs):
        nonlocal ids
        if z == us.MAX_ZOOM or sum(110 + 7 * len(a[4]) for a in addrs) < 1.6 * us.CAP:
            info, after = us.write_shard(tmp, z, x, y, [], addrs, meta, ids)
            if info["raw"] <= us.CAP or z == us.MAX_ZOOM:
                ids = after
                db = sqlite3.connect(tmp)
                db.executemany("INSERT OR REPLACE INTO meta VALUES(?,?)", [("address_source", s["id"]), ("attribution", s["credit"]), ("license", s["licence"]),
                               ("license_url", s["link"]), ("notice", s["notice"]), ("overture_license", ""), ("overture_places", "0")])
                db.commit()
                db.close()
                raw = tmp.read_bytes()
                tmp.unlink()
                packed = lzma.compress(raw, preset=6)
                out.append(({"z": z, "x": x, "y": y, "size": len(packed), "sha256": hashlib.sha256(packed).hexdigest(), "raw": len(raw),
                             "raw_sha256": hashlib.sha256(raw).hexdigest(), "address_points": info["address_points"]}, packed))
                return
        split(z + 1, addrs)

    def split(z, addrs):
        kids = {}
        for st, name, ctx, loc, pts in addrs:
            parts = {}
            for p in pts:
                parts.setdefault(us.tile(p[1] / 1e5, p[2] / 1e5, z), []).append(p)
            for k, v in parts.items():
                kids.setdefault(k, []).append((st, name, ctx, loc, v))
        for k in sorted(kids):
            emit(z, *k, kids[k])

    split(us.MIN_ZOOM, [(slug, *r) for r in rows])
    assert ids["addr"] <= first + BLOCK and ids["addr"] < LIMIT, f"{s['id']}: too many streets for its id block"
    return out


def write_pmtiles(path, parts):
    from pmtiles.tile import Compression, TileType, zxy_to_tileid
    from pmtiles.writer import Writer
    with open(path, "wb") as f:
        w = Writer(f)
        for c, packed in sorted(parts, key=lambda p: zxy_to_tileid(p[0]["z"], p[0]["x"], p[0]["y"])):
            w.write_tile(zxy_to_tileid(c["z"], c["x"], c["y"]), packed)
        w.finalize({"tile_type": TileType.UNKNOWN, "tile_compression": Compression.NONE, "min_zoom": us.MIN_ZOOM, "max_zoom": us.MAX_ZOOM, "min_lon_e7": -1800000000,
                    "min_lat_e7": -850000000, "max_lon_e7": 1800000000, "max_lat_e7": 850000000, "center_zoom": us.MIN_ZOOM, "center_lon_e7": 0, "center_lat_e7": 0},
                   {"format": "lowbridge-address-layer", "format_major": 1})


def build(work, only=None):
    import duckdb
    work = Path(work)
    for p in ("pack", "built"):
        (work / p).mkdir(exist_ok=True)
    for s in catalogue()["sources"]:
        slug, done = s["slug"], work / "built" / f"{s['slug']}.json"
        if s.get("off") or (only and slug not in only) or (done.exists() and not only):
            continue
        cur = duckdb.connect().execute(f"SELECT number, street, postcode, postal_city, locality, lat, lon FROM '{work / 'src' / slug}.parquet' WHERE dataset = ? "
                                       "ORDER BY street, postcode, postal_city, number, lat, lon", [s["id"]])

        def rows():
            while chunk := cur.fetchmany(100_000):
                yield from chunk
        parts = shards(streets(rows(), s["state"]), s, work / f"{slug}.tmp")
        if not parts:
            us.log(f"{slug}: no usable addresses")
            continue
        tmp = work / "pack" / f"{slug}.part"
        write_pmtiles(tmp, parts)
        h = hashlib.sha256(tmp.read_bytes()).hexdigest()
        for old in (work / "pack").glob(f"{slug}-????????.pmtiles"):
            old.unlink()
        name = f"{slug}-{h[:8]}.pmtiles"
        tmp.rename(work / "pack" / name)
        n = sum(c["address_points"] for c, _ in parts)
        done.write_text(json.dumps({"slug": slug, "file": name, "size": (work / "pack" / name).stat().st_size, "sha256": h, "address_points": n, "shards": [c for c, _ in parts]}))
        us.log(f"{slug}: {n} addresses, {len(parts)} shards, {(work / 'pack' / name).stat().st_size / 1e6:.1f} MB")


def manifest(work):
    work, c = Path(work), catalogue()
    out = []
    for s in c["sources"]:
        f = work / "built" / f"{s['slug']}.json"
        if f.exists() and not s.get("off"):
            out.append({k: s[k] for k in ("id", "slug", "name", "state", "credit", "licence", "link", "notice")} | json.loads(f.read_text()))
    text = "Address sources of the Lowbridge address layers. Each source is a file of its own.\n\n" + "\n".join(
        f"{s['name']} ({s['file']})\n  {s['credit']}\n  Terms: {s['licence']}\n  {s['link']}\n" + (f"  {s['notice']}\n" if s["notice"] else "") for s in out)
    (work / "pack" / "LICENSES.txt").write_text(text)
    m = {"format": "lowbridge-address-layers", "format_major": 1, "search_version": "1.4", "overture_release": c["overture_release"], "sources": out}
    (work / "pack" / "manifest.json").write_text(json.dumps(m, separators=(",", ":"), ensure_ascii=False))
    print(len(out), "sources,", sum(s["address_points"] for s in out), "addresses,", round(sum(s["size"] for s in out) / 1e6, 1), "MB; manifest", (work / "pack" / "manifest.json").stat().st_size)


def verify(work):
    from pmtiles.reader import MmapSource, Reader
    pack_dir = Path(work) / "pack"
    m, bad, spans, n = json.loads((pack_dir / "manifest.json").read_text()), [], [], 0
    left_out = {s["id"] for s in catalogue()["left_out"]}
    for s in m["sources"]:
        assert s["id"] not in left_out, s["id"]
        if hashlib.sha256((pack_dir / s["file"]).read_bytes()).hexdigest() != s["sha256"]:
            bad.append((s["slug"], "file hash"))
        with open(pack_dir / s["file"], "rb") as f:
            get = Reader(MmapSource(f)).get
            for c in s["shards"]:
                n += 1
                d = get(c["z"], c["x"], c["y"])
                raw = lzma.decompress(d) if d and hashlib.sha256(d).hexdigest() == c["sha256"] else b""
                if hashlib.sha256(raw).hexdigest() != c["raw_sha256"]:
                    bad.append((s["slug"], c["z"], c["x"], c["y"], "bytes"))
                    continue
                db = sqlite3.connect(":memory:")
                db.deserialize(raw)
                meta = dict(db.execute("SELECT key, value FROM meta"))
                a, b = db.execute("SELECT min(id), max(id) FROM addr_street").fetchone()
                spans.append((a, b))
                ok = db.execute("PRAGMA quick_check").fetchone()[0] == "ok" and meta["address_source"] == s["id"] and meta["attribution"] == s["credit"]
                if not ok or db.execute("SELECT count(*) FROM place").fetchone()[0] or int(meta["address_points"]) != c["address_points"]:
                    bad.append((s["slug"], c["z"], c["x"], c["y"], "content"))
    spans.sort()
    bad += [("ids", x, y) for x, y in zip(spans, spans[1:]) if x[1] >= y[0]]
    if spans and spans[0][0] <= BASE:
        bad.append(("ids", "inside the search shards' range"))
    print(len(m["sources"]), "sources,", n, "shards,", len(bad), "problems", bad[:5])
    sys.exit(bool(bad))


if __name__ == "__main__":
    cmd, a = sys.argv[1], sys.argv[2:]
    if cmd == "build":
        build(a[0], a[1].split(",") if len(a) > 1 else None)
    else:
        {"fetch": fetch, "manifest": manifest, "verify": verify}[cmd](a[0])
