"""Add the places a newer builder lists to an already published US search set, without rebuilding it (docs/interfaces/search.md).

The set published as us-20261217-v1 was built before the builder read OpenStreetMap relations and airports, ranked places that have
their own Wikidata or Wikipedia entry higher, and kept Overture's large well-known places. Building it again takes the Geofabrik
extracts and all the Overture inputs; this adds only what those changes add, shard by shard, and leaves every other shard as it was.

    osmium tags-filter us.osm.pbf r/amenity r/shop r/tourism r/leisure r/office r/healthcare r/craft \\
        nwr/aeroway=aerodrome nwr/boundary=national_park nwr/wikidata nwr/wikipedia -o filtered.osm.pbf
    uv run --with osmium,shapely python scripts/ww/patch_search.py candidates filtered.osm.pbf us.geojson WORK   # OSM rows -> WORK/osm.jsonl
    uv run --with pyarrow,shapely python scripts/ww/patch_search.py overture us.geojson WORK                     # Overture -> WORK/overture.jsonl
    uv run --with pmtiles python scripts/ww/patch_search.py scan SET WORK            # rows of the set that bear on those -> WORK/scan.pkl
    uv run python scripts/ww/patch_search.py plan WORK                               # what to add, raise and drop -> WORK/plan.json.xz
    uv run --with pmtiles python scripts/ww/patch_search.py apply SET WORK OUT       # OUT/search.pmtiles, manifest.json, LICENSES.txt
    uv run --with pmtiles python scripts/ww/patch_search.py verify SET WORK OUT

SET is a folder with the published search.pmtiles, manifest.json and LICENSES.txt. us.geojson is one Feature around the states.
`apply` and `verify` need only SET and WORK/plan.json.xz, so they can run where the upload key is; `apply` prints a digest of the
rows of the whole set, which is the same wherever it ran from the same plan.
"""
import collections
import hashlib
import json
import lzma
import math
import os
import pickle
import re
import shutil
import sqlite3
import struct
import sys
import time
from multiprocessing import Pool
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "searchq"), str(HERE.parent / "lb084")]
from search_features import GREEN, NOTABLE_RANK, OTHER_POI, POI, SAME_PLACE_M, TAG_KEYS, feature, relation_wanted, site_box  # noqa: E402
from search_shards import tile, words  # noqa: E402

FAR_SAME_NAME_M = 400       # add_overture's far_m: an Overture row of the very same name this close is the same place
OTHER_DETAILS = {f"{k}={v}" for k, v in OTHER_POI}
AERODROME = "aeroway=aerodrome"
AIRPORT_KINDS = ("overture=airport", "overture=air_transport_facility_or_service")
AIRPORT_M = 3000            # an airport is large and the two maps put its point far apart
NO_TAGS = ("",) * len(TAG_KEYS)


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


def metres(a_lat, a_lon, b_lat, b_lon):
    return 111320 * math.hypot(a_lat - b_lat, (a_lon - b_lon) * math.cos(math.radians(a_lat)))


def group_of(kind, name, detail):
    """Rows of one group and close together are one place (build_search_index.list_once)."""
    return (kind, name.casefold(), "green" if detail in GREEN else detail)


def us_area(path):
    from shapely.geometry import Point, shape
    from shapely.prepared import prep
    d = json.loads(Path(path).read_text())
    area = prep(shape(d["geometry"]))
    # Puerto Rico and the islands east of it are not in the published set
    return lambda lat, lon: not (lat < 20 and lon > -70) and area.contains(Point(lon, lat))


# ---------------------------------------------------------------- 1. OSM rows


def candidates(pbf, area_path, work):
    """Every relation the builder lists, and every node or way whose row it changed: an airport or national park, or a place
    with its own Wikidata or Wikipedia entry."""
    import osmium
    from osm_relations import relations
    inside, out = us_area(area_path), []

    def add(t, ot, oid, lat, lon, ext=None):
        name, found = t.get("name"), feature(t)
        hn, st = t.get("addr:housenumber"), t.get("addr:street")
        if not inside(lat, lon):
            return
        ctx = f"{t.get('addr:city', '')} {t.get('addr:postcode', '')}".strip()
        row = {"lat": lat, "lon": lon, "ot": ot, "oid": oid, "ctx": ctx, "ext": ext}
        if ot == "r" and hn and st:
            out.append(row | {"kind": 0, "name": f"{hn} {st}", "detail": "", "rank": 10, "tags": None, "listed": False})
        if not name or "place" in t or "highway" in t or not found:
            return
        detail, rank = found
        listed = ot != "r" and any(k in t for k in POI)     # the old builder had these rows; only their rank changes
        if ot != "r" and rank < NOTABLE_RANK and detail not in OTHER_DETAILS:
            return
        tags = tuple(t.get(x, "") for x in TAG_KEYS)
        out.append(row | {"kind": 3, "name": name, "detail": detail, "rank": rank, "tags": tags if any(tags) else None, "listed": listed})

    wanted_keys = set(POI) | {k for k, _ in OTHER_POI}

    class H(osmium.SimpleHandler):
        def node(self, n):
            if n.tags and n.location.valid() and any(k in n.tags for k in wanted_keys):
                add(n.tags, "n", n.id, n.location.lat, n.location.lon)

        def way(self, w):
            if not w.tags or not any(k in w.tags for k in wanted_keys):
                return
            if box := site_box(w):
                add(w.tags, "w", w.id, (box[0] + box[2]) / 2, (box[1] + box[3]) / 2, list(box))
                return
            try:
                loc = w.nodes[len(w.nodes) // 2].location
            except Exception:  # noqa: BLE001  (an empty way; the builder skips it the same way)
                return
            if loc.valid():
                add(w.tags, "w", w.id, loc.lat, loc.lon)

    H().apply_file(pbf, locations=True, idx="flex_mem")
    log(f"nodes and ways: {len(out)}")
    extents = {}
    for rid, tags, lat, lon in relations(pbf, relation_wanted, extents):
        add(tags, "r", rid, lat, lon, extents.get(rid))
    ts = osmium.io.Reader(pbf).header().get("osmosis_replication_timestamp") or ""
    (Path(work) / "osm.json").write_text(json.dumps({"osm_timestamp": ts}))
    with open(Path(work) / "osm.jsonl", "w") as f:
        for r in out:
            f.write(json.dumps(r) + "\n")
    log(f"osm rows: {len(out)} {collections.Counter((r['ot'], r['kind']) for r in out)}")


# ---------------------------------------------------------------- 2. Overture


def overture(area_path, work, release="2026-11-18.0"):
    """The Overture places the old filter dropped and add_overture now keeps: large well-known places no other provider lists."""
    import pyarrow.dataset as ds
    import pyarrow.fs as pafs
    import add_overture as ao
    import merge_overture as mo
    import us_search as us
    inside = us_area(area_path)
    kw = {"anonymous": True, "region": "us-west-2"}
    if os.environ.get("HTTPS_PROXY"):
        kw["proxy_options"] = os.environ["HTTPS_PROXY"]
    if os.environ.get("SSL_CERT_FILE"):
        kw["tls_ca_file_path"] = os.environ["SSL_CERT_FILE"]
    data = ds.dataset(f"overturemaps-us-west-2/release/{release}/theme=places/type=place/", filesystem=pafs.S3FileSystem(**kw), format="parquet")
    lon, lat = ds.field("bbox", "xmin"), ds.field("bbox", "ymin")
    boxes = [(lon >= w) & (lon <= e) & (lat >= s) & (lat <= n)
             for w, s, e, n in ((-125, 24.3, -66.8, 49.5), (-180, 51, -129, 72), (-161, 18.5, -154, 22.5))]
    table = data.to_table(
        columns={"id": ds.field("id"), "name": ds.field("names", "primary"), "cat": ds.field("taxonomy", "primary"),
                 "basic_category": ds.field("basic_category"), "brand": ds.field("brand", "names", "primary"),
                 "brand_wikidata": ds.field("brand", "wikidata"), "confidence": ds.field("confidence"),
                 "operating_status": ds.field("operating_status"), "sources": ds.field("sources"), "addresses": ds.field("addresses"),
                 "geometry": ds.field("geometry")},
        filter=(boxes[0] | boxes[1] | boxes[2]) & ds.field("basic_category").isin(sorted(ao.LANDMARK_KINDS))
        & (ds.field("confidence") >= ao.LANDMARK_CONFIDENCE))
    log(f"overture: {table.num_rows} large places of these kinds")
    new = []
    for r in table.to_pylist():
        sources, address = r.pop("sources") or [], (r.pop("addresses") or [{}])[0]
        point = r.pop("geometry")           # WKB: byte order, type, x, y
        x, y = struct.unpack("<dd" if point[0] else ">dd", point[5:21])
        r |= {"datasets": [s["dataset"] for s in sources], "licenses": [s["license"] for s in sources],
              "update_times": [s["update_time"] for s in sources], "locality": address.get("locality"), "postcode": address.get("postcode"),
              "lat": y, "lon": x}
        # only what the provider rule dropped, under the licences us_search.filter_places allows, on US ground
        if (not [d for d in r["datasets"] if d not in mo.NOT_PROVIDERS] and r["licenses"]
                and all(x in us.PLACE_LICENCES for x in r["licenses"]) and inside(y, x)):
            new.append(r)
    new.sort(key=lambda r: r["id"])
    recs = mo.dedupe(ao.place_records(new, release))
    with open(Path(work) / "overture.jsonl", "w") as f:
        for r in recs:
            f.write(json.dumps({k: r[k] for k in ("id", "name", "brand", "wikidata", "kind", "lat", "lon", "locality", "postcode")}) + "\n")
    log(f"overture: {len(new)} dropped by the old rule, {len(recs)} to consider")


def load(work, name):
    p = Path(work) / name
    return [json.loads(line) for line in p.read_text().splitlines()] if p.exists() else []


# ---------------------------------------------------------------- 3. what the set already has

WANT = {}


def cell(lat, lon, d):
    return (round(lat / d), round(lon / d))


def around(lat, lon, d):
    cy, cx = cell(lat, lon, d)
    return [(cy + dy, cx + dx) for dy in (-1, 0, 1) for dx in (-1, 0, 1)]


def open_blob(path, data):
    path.write_bytes(data)
    return sqlite3.connect(path)


class Set:
    """The published set: its manifest and the packed bytes of each shard."""

    def __init__(self, folder):
        from pmtiles.reader import MmapSource, Reader
        self.folder = Path(folder)
        self.manifest = json.loads((self.folder / "manifest.json").read_text())
        self.file = open(self.folder / "search.pmtiles", "rb")
        self.reader = Reader(MmapSource(self.file))
        self.shards = {(c["z"], c["x"], c["y"]): c for c in self.manifest["shards"]}

    def packed(self, key):
        return self.reader.get(*key)


def scan_one(args):
    import merge_overture as mo
    folder, key, tmp = args
    if "set" not in WANT:
        WANT["set"] = Set(folder)
    path = Path(tmp) / f"scan-{os.getpid()}.sqlite"
    db = open_blob(path, lzma.decompress(WANT["set"].packed(key)))
    out = {"key": key, "rows": [], "near": [], "ctx": collections.Counter(), "towns": [], "max_id": 0, "places": 0}
    names, ids, norms = WANT["names"], WANT["ids"], WANT["norms"]
    for pid, kind, name, ctx, detail, la, lo, rank, ot, oid, source, am, shop, tour, brand, bwd in db.execute(
            "SELECT p.id, p.kind, p.name, p.context, p.detail, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id, p.source, "
            "t.amenity, t.shop, t.tourism, t.brand, t.brand_wikidata FROM place p LEFT JOIN poi_tag t ON t.id = p.id"):
        out["places"] += 1
        out["max_id"] = max(out["max_id"], pid)
        lat, lon = la / 1e7, lo / 1e7
        if kind == 2:
            out["towns"].append((name, lat, lon))
            continue
        if kind == 1:
            continue
        if ctx:
            c = cell(lat, lon, 0.01)
            if c in WANT["ctx_cells"]:
                out["ctx"][c, ctx] += 1
        norm = "".join(mo.norm(name)) if kind == 3 else ""
        if name.casefold() in names or (ot, oid) in ids or (source == "overture" and norm in norms):
            out["rows"].append((pid, kind, name, detail, lat, lon, rank, ot, oid, source, am is not None, norm))
        if kind == 3 and cell(lat, lon, 0.005) in WANT["near_cells"]:
            out["near"].append({"name": name, "lat": lat, "lon": lon, "brand": brand or "", "wikidata": bwd or "",
                                "group": mo.group((am or "", shop or "", "", tour or ""))})
    db.close()
    path.unlink()
    return out


def wanted(work):
    """Run in the parent and in every worker."""
    import merge_overture as mo
    osm, ov = load(work, "osm.jsonl"), load(work, "overture.jsonl")
    WANT["names"] = {r["name"].casefold() for r in osm}
    WANT["ids"] = {(r["ot"], r["oid"]) for r in osm}
    WANT["norms"] = {"".join(mo.norm(r["name"])) for r in osm if r["kind"] == 3}
    WANT["ctx_cells"] = {c for r in osm + ov for c in around(r["lat"], r["lon"], 0.01)}
    WANT["near_cells"] = {c for r in ov for c in around(r["lat"], r["lon"], 0.005)}


def scan(folder, work, jobs=None):
    keys = sorted(Set(folder).shards)
    res = {"keys": keys, "rows": [], "near": [], "ctx": collections.Counter(), "towns": [], "max_id": 0, "places": 0}
    with Pool(int(jobs) if jobs else None, wanted, (work,)) as pool:
        for n, o in enumerate(pool.imap_unordered(scan_one, [(folder, k, work) for k in keys], chunksize=4), 1):
            res["rows"] += [(o["key"], *r) for r in o["rows"]]
            res["near"] += o["near"]
            res["ctx"].update(o["ctx"])
            res["towns"] += o["towns"]
            res["max_id"] = max(res["max_id"], o["max_id"])
            res["places"] += o["places"]
            if n % 200 == 0 or n == len(keys):
                log(f"scanned {n}/{len(keys)} shards, {res['places']} places, {len(res['rows'])} rows kept")
    with open(Path(work) / "scan.pkl", "wb") as f:
        pickle.dump(res, f, protocol=4)


# ---------------------------------------------------------------- 4. the plan


class Contexts:
    """The town line of a new row, as the builder fills one: from its own tags, else what is written around it."""

    def __init__(self, ctx, towns):
        self.cells = collections.defaultdict(collections.Counter)
        for (c, text), n in ctx.items():
            self.cells[c][text] += n
        self.towns = collections.defaultdict(list)
        for name, lat, lon in towns:
            self.towns[cell(lat, lon, 0.25)].append((name, lat, lon))

    def of(self, lat, lon, own):
        if re.search(r"\b\d{5}\b", own):
            return own
        c = collections.Counter(self.cells.get(cell(lat, lon, 0.01), {}))
        if not c:
            for k in around(lat, lon, 0.01):
                c.update(self.cells.get(k, {}))
        if c:
            return c.most_common(1)[0][0]
        if own:
            return own
        near = [(metres(lat, lon, a, b), name) for k in around(lat, lon, 0.25) for name, a, b in self.towns.get(k, ())]
        return min(near)[1] if near else ""


def shard_for(shards, lat, lon):
    """The shard that holds the point; for ground the set has no shard for, the new one that keeps the set a partition."""
    for z in range(8, 14):
        k = (z, *tile(lat, lon, z))
        if k in shards:
            return k, False
    z = 8
    while z < 13:
        x, y = tile(lat, lon, z)
        if not any(c > z and cx >> (c - z) == x and cy >> (c - z) == y for c, cx, cy in shards):
            break
        z += 1
    return (z, *tile(lat, lon, z)), True


def same_as(row, lat, lon, detail):
    """Whether a row of the same name at (lat, lon) is the added OpenStreetMap place `row` though it is farther off than
    two listings of a shop would be: inside the ground the relation covers, or an airport's other point."""
    s, w, n, e = row["ext"] or (0, 0, -1, 0)
    if s <= lat <= n and w <= lon <= e:
        return True
    return row["detail"] == AERODROME and detail in AIRPORT_KINDS and metres(row["lat"], row["lon"], lat, lon) <= AIRPORT_M


def plan_rows(osm, ov, found, shards):
    """Returns {shard: {"add": [...], "rank": {id: rank}, "tags": {id: tags}, "drop": [ids]}} and counts."""
    import merge_overture as mo
    ctx = Contexts(found["ctx"], found["towns"])
    by_id, groups, over = collections.defaultdict(list), collections.defaultdict(list), collections.defaultdict(list)
    named = collections.Counter()       # OpenStreetMap places of a name, to tell a chain's branches from one place
    for key, pid, kind, name, detail, lat, lon, rank, ot, oid, source, has_tags, norm in found["rows"]:
        row = {"shard": key, "id": pid, "lat": lat, "lon": lon, "rank": rank, "has_tags": has_tags}
        by_id[ot, oid, kind].append(row)
        if source == "overture":
            over[norm].append(row | {"detail": detail})
        else:
            groups[group_of(kind, name, detail)].append(row)
            named[norm] += kind == 3
    changes = collections.defaultdict(lambda: {"add": [], "rank": {}, "tags": {}, "drop": set()})
    counts = collections.Counter()

    def raise_row(row, rank, tags):
        if row.get("new"):
            row["rank"] = max(row["rank"], rank)
            row["tags"] = row["tags"] or tags
            return
        c = changes[row["shard"]]
        if rank > row["rank"]:
            row["rank"] = rank
            c["rank"][row["id"]] = rank
            counts["ranked_higher"] += 1
        if tags and not row["has_tags"]:
            row["has_tags"] = True
            c["tags"][row["id"]] = tags

    added = []
    # nodes and ways first, as list_once does, then the better known, then a stable order
    for r in sorted(osm, key=lambda r: (r["ot"] == "r", -r["rank"], r["ot"], r["oid"], r["kind"])):
        tags = tuple(r["tags"]) if r["tags"] else None
        same_id = by_id.get((r["ot"], r["oid"], r["kind"]))
        if same_id:
            for row in same_id:
                raise_row(row, r["rank"], tags)
            continue
        if r["listed"]:         # newer than the published set, not something the old builder left out
            counts["newer_than_the_set"] += 1
            continue
        group = groups[group_of(r["kind"], r["name"], r["detail"])]
        s, w, n, e = r["ext"] or (r["lat"], r["lon"], r["lat"], r["lon"])
        there = [x for x in group
                 if (s <= x["lat"] <= n and w <= x["lon"] <= e) or metres(r["lat"], r["lon"], x["lat"], x["lon"]) < SAME_PLACE_M]
        if there:
            raise_row(min(there, key=lambda x: metres(r["lat"], r["lon"], x["lat"], x["lon"])), r["rank"], tags)
            counts["listed_already"] += 1
            continue
        row = {"new": True, "kind": r["kind"], "name": r["name"], "detail": r["detail"], "lat": r["lat"], "lon": r["lon"],
               "rank": r["rank"], "ot": r["ot"], "oid": r["oid"], "tags": tags, "source": "osm", "ext": r["ext"],
               "context": ctx.of(r["lat"], r["lon"], r["ctx"])}
        group.append(row)
        added.append(row)
    counts["osm_added"] = len(added)
    counts["osm_addresses_added"] = sum(r["kind"] == 0 for r in added)

    # An Overture row of the same name next to a place just added is the same place, and the OpenStreetMap row wins, as in
    # merge_overture.unmatched: within 150 m, or FAR_SAME_NAME_M when the name is not a chain's. A car park only replaces a car park.
    new = [(r, "".join(mo.norm(r["name"]))) for r in added if r["kind"] == 3]
    named.update(norm for _, norm in new)
    for r, norm in new:
        reach = FAR_SAME_NAME_M if named[norm] < 3 else mo.RADIUS_M
        for x in over.get(norm, ()):
            if r["detail"] == "amenity=parking" and "parking" not in x["detail"]:
                continue
            twin = metres(r["lat"], r["lon"], x["lat"], x["lon"]) <= reach or same_as(r, x["lat"], x["lon"], x["detail"])
            if twin and x["id"] not in changes[x["shard"]]["drop"]:
                changes[x["shard"]]["drop"].add(x["id"])
                counts["overture_replaced"] += 1

    existing = found["near"] + [{"name": r["name"], "lat": r["lat"], "lon": r["lon"], "brand": "", "wikidata": "", "group": ""}
                                for r in added if r["kind"] == 3]
    recs = [r | {"tags": ("", r["kind"], "", "")} for r in ov]
    # one record a place: none where the same name is already within SAME_PLACE_M, or is the same place by same_as
    there, mapped = collections.defaultdict(list), collections.defaultdict(list)
    for x in found["near"]:
        there["".join(mo.norm(x["name"]))].append((x["lat"], x["lon"]))
    for r, norm in new:
        there[norm].append((r["lat"], r["lon"]))
        mapped[norm].append(r)
    fresh = []
    for r in mo.unmatched(recs, existing, far_m=FAR_SAME_NAME_M):
        norm, detail = "".join(mo.norm(r["name"])), f"overture={r['kind']}"
        if any(metres(r["lat"], r["lon"], *p) < SAME_PLACE_M for p in there[norm]) or any(same_as(x, r["lat"], r["lon"], detail) for x in mapped[norm]):
            continue
        there[norm].append((r["lat"], r["lon"]))
        fresh.append(r)
    for r in fresh:
        zc = r["postcode"][:5]
        own = f"{r['locality'].title()} {zc if re.match(r'^[0-9]{5}$', zc) else ''}".strip() if r["locality"] else ""
        added.append({"new": True, "kind": 3, "name": r["name"], "detail": f"overture={r['kind']}", "lat": r["lat"], "lon": r["lon"],
                      "rank": 15, "ot": "o", "oid": mo.osm_id(r["id"]), "tags": None, "source": "overture",
                      "context": own or ctx.of(r["lat"], r["lon"], "")})
    counts["overture_added"] = len(fresh)

    new_shards = set()
    for r in sorted(added, key=lambda r: (tile(r["lat"], r["lon"], 13), r["ot"], r["oid"], r["kind"])):
        key, is_new = shard_for(shards | new_shards, r["lat"], r["lon"])
        if is_new:
            new_shards.add(key)
        changes[key]["add"].append(r)
    nid = found["max_id"]
    for key in sorted(changes):
        for r in changes[key]["add"]:
            nid += 1
            r["id"] = nid
    counts["new_shards"] = len(new_shards)
    counts["max_id"] = nid
    assert nid < 1 << 26, "the app packs a place id into 26 bits"
    return {k: v for k, v in changes.items() if v["add"] or v["rank"] or v["tags"] or v["drop"]}, new_shards, counts


def plan(folder_work):
    work = Path(folder_work)
    osm, ov = load(work, "osm.jsonl"), load(work, "overture.jsonl")
    with open(work / "scan.pkl", "rb") as f:
        found = pickle.load(f)
    changes, new_shards, counts = plan_rows(osm, ov, found, set(found["keys"]))
    counts["places_before"] = found["places"]
    counts["osm_timestamp"] = json.loads((work / "osm.json").read_text())["osm_timestamp"]
    save_plan(work, changes, new_shards, dict(counts), time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    log(f"plan: {len(changes)} shards change; {dict(counts)}")


def save_plan(work, changes, new_shards, counts, built_at):
    """One file, with all that `apply` needs besides the published set."""
    data = {"built_at": built_at, "counts": counts, "new_shards": sorted(new_shards),
            "changes": [[list(k), c["add"], c["rank"], c["tags"], sorted(c["drop"])] for k, c in sorted(changes.items())]}
    (Path(work) / "plan.json.xz").write_bytes(lzma.compress(json.dumps(data, separators=(",", ":"), sort_keys=True).encode()))


def load_plan(work):
    d = json.loads(lzma.decompress((Path(work) / "plan.json.xz").read_bytes()))
    changes = {tuple(k): {"add": add, "rank": {int(i): v for i, v in rank.items()}, "tags": {int(i): v for i, v in tags.items()},
                          "drop": set(drop)} for k, add, rank, tags, drop in d["changes"]}
    return {"changes": changes, "new_shards": {tuple(k) for k in d["new_shards"]}, "counts": d["counts"], "built_at": d["built_at"]}


# ---------------------------------------------------------------- 5. the patched set


def brand_rows(db):
    return [(i, b) for i, nm, b in db.execute("SELECT p.id, p.name, t.brand FROM place p JOIN poi_tag t ON t.id = p.id WHERE t.brand != ''")
            if not set(words(b)) <= set(words(nm))]


def content_digest(db):
    """What a shard holds, whatever SQLite laid it out: the same plan gives the same digest on another machine."""
    h = hashlib.sha256()
    for sql in ("SELECT * FROM meta WHERE key != 'built_at' ORDER BY key", "SELECT * FROM place ORDER BY id", "SELECT * FROM poi_tag ORDER BY id",
                "SELECT * FROM overture_place ORDER BY id", "SELECT * FROM addr_street ORDER BY id"):
        for row in db.execute(sql):
            h.update(repr(row).encode())
    return h.hexdigest()


def set_digest(keys, changed, published):
    """Over the shards in tile order: the rows of a rewritten one, the bytes of one that was left as it was."""
    return hashlib.sha256("".join(f"{k} {changed.get(k) or published.shards[k]['sha256']}\n" for k in keys).encode()).hexdigest()


def patch_db(db, change, source_version, built_at):
    drop = sorted(change["drop"])
    for t in ("place", "poi_tag", "overture_place"):
        db.executemany(f"DELETE FROM {t} WHERE id = ?", [(i,) for i in drop])
    db.executemany("UPDATE place SET rank = ? WHERE id = ?", [(v, i) for i, v in change["rank"].items()])
    db.executemany("INSERT OR IGNORE INTO poi_tag VALUES(?,?,?,?,?,?,?)", [(i, *t) for i, t in change["tags"].items()])
    db.executemany("INSERT INTO place(id, kind, name, context, detail, lat_e7, lon_e7, rank, osm_type, osm_id, source) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                   [(r["id"], r["kind"], r["name"], r["context"], r["detail"], round(r["lat"] * 1e7), round(r["lon"] * 1e7), r["rank"],
                     r["ot"], r["oid"], r["source"]) for r in change["add"]])
    db.executemany("INSERT INTO poi_tag VALUES(?,?,?,?,?,?,?)", [(r["id"], *r["tags"]) for r in change["add"] if r["tags"]])
    db.execute("DROP TABLE brand_fts")
    db.execute("CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3')")
    db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", brand_rows(db))
    db.execute("INSERT INTO place_fts(place_fts) VALUES('rebuild')")
    for t in ("place_fts", "brand_fts"):
        db.execute(f"INSERT INTO {t}({t}) VALUES('optimize')")
    db.execute("UPDATE meta SET value = (SELECT CAST(count(*) AS TEXT) FROM place WHERE source = 'overture') WHERE key = 'overture_places'")
    db.executemany("INSERT OR REPLACE INTO meta VALUES(?,?)", [("built_at", built_at), ("patched_from", source_version)])
    db.commit()
    db.execute("VACUUM")


def entry(key, raw, packed, states, places, address_points):
    z, x, y = key
    return {"z": z, "x": x, "y": y, "size": len(packed), "sha256": hashlib.sha256(packed).hexdigest(), "raw": len(raw),
            "raw_sha256": hashlib.sha256(raw).hexdigest(), "states": states, "places": places, "address_points": address_points}


def apply_one(args):
    folder, key, change, is_new, parts, source_version, state_meta, built_at = args
    if "set" not in WANT:
        WANT["set"] = Set(folder)
    path = Path(parts) / f"work-{os.getpid()}.sqlite"
    if is_new:
        import us_search as us
        state = state_meta[0]
        rows = [(state, (r["kind"], r["name"], r["context"], r["detail"], round(r["lat"] * 1e7), round(r["lon"] * 1e7), r["rank"], r["ot"],
                         r["oid"], r["source"], *(r["tags"] or (None,) * 6), None, None, None, None)) for r in change["add"]]
        us.write_shard(path, *key, rows, [], {state: state_meta[1]}, {"place": change["add"][0]["id"] - 1, "addr": 0})
        db = sqlite3.connect(path)
        db.executemany("INSERT OR REPLACE INTO meta VALUES(?,?)", [("built_at", built_at), ("patched_from", source_version)])
        db.commit()
        states, address_points = [state], 0
    else:
        db = open_blob(path, lzma.decompress(WANT["set"].packed(key)))
        patch_db(db, change, source_version, built_at)
        old = WANT["set"].shards[key]
        states, address_points = old["states"], old["address_points"]
    places = db.execute("SELECT count(*) FROM place").fetchone()[0]
    digest = content_digest(db)
    db.close()
    raw = path.read_bytes()
    path.unlink()
    packed = lzma.compress(raw, preset=6)
    (Path(parts) / "{}_{}_{}.xz".format(*key)).write_bytes(packed)
    return entry(key, raw, packed, states, places, address_points), digest


def nearest_state(published, key):
    z, x, y = key
    at = lambda z, x, y: ((x + 0.5) / 2 ** z, (y + 0.5) / 2 ** z)
    ax, ay = at(z, x, y)
    return min(published.shards.values(), key=lambda c: math.dist(at(c["z"], c["x"], c["y"]), (ax, ay)))["states"][0]


def apply(folder, work, out, jobs=None):
    from pmtiles.tile import Compression, TileType, zxy_to_tileid
    from pmtiles.writer import Writer
    work, out = Path(work), Path(out)
    parts = out / "parts"
    parts.mkdir(parents=True, exist_ok=True)
    published = Set(folder)
    p = load_plan(work)
    source = Path(published.manifest.get("version", "us-20261217-v1")).name
    states = published.manifest["states"]
    todo = []
    for key, change in sorted(p["changes"].items()):
        state_meta = None
        if key in p["new_shards"]:
            state = nearest_state(published, key)
            state_meta = (state, {"osm_timestamp": "", "address_sources": "", "overture_license": ""})
        todo.append((folder, key, change, key in p["new_shards"], str(parts), source, state_meta, p["built_at"]))
    changed, digests = {}, {}
    with Pool(int(jobs) if jobs else None) as pool:
        for n, (c, digest) in enumerate(pool.imap_unordered(apply_one, todo, chunksize=2), 1):
            changed[c["z"], c["x"], c["y"]] = c
            digests[c["z"], c["x"], c["y"]] = digest
            if n % 100 == 0 or n == len(todo):
                log(f"patched {n}/{len(todo)} shards")

    keys = sorted(published.shards.keys() | changed.keys(), key=lambda k: zxy_to_tileid(*k))
    info = published.reader.metadata()
    header = published.reader.header()
    arc = out / "search.pmtiles"
    with open(arc, "wb") as f:
        w = Writer(f)
        for k in keys:
            data = (parts / "{}_{}_{}.xz".format(*k)).read_bytes() if k in changed else published.packed(k)
            w.write_tile(zxy_to_tileid(*k), data)
        w.finalize({x: header[x] for x in ("tile_type", "tile_compression", "min_zoom", "max_zoom", "min_lon_e7", "min_lat_e7", "max_lon_e7",
                                           "max_lat_e7", "center_zoom", "center_lon_e7", "center_lat_e7")}
                   | {"tile_type": TileType.UNKNOWN, "tile_compression": Compression.NONE}, info)
    shutil.copyfile(published.folder / "LICENSES.txt", out / "LICENSES.txt")
    shards = [changed.get(k) or published.shards[k] for k in keys]
    for k, c in changed.items():
        states[c["states"][0]]["places"] += c["places"] - published.shards.get(k, {"places": 0})["places"]
    files = [{"name": n, "size": (out / n).stat().st_size, "sha256": sha_file(out / n)} for n in ("search.pmtiles", "LICENSES.txt")]
    stamp = p["counts"].pop("osm_timestamp", "")
    manifest = published.manifest | {"files": files, "shards": shards, "states": states, "patched_from": source,
                                     "patch": {"osm_timestamp": stamp, **p["counts"]}}
    (out / "manifest.json").write_text(json.dumps(manifest, separators=(",", ":")))
    shutil.rmtree(parts)
    log(f"{arc}: {len(keys)} shards ({len(changed)} rewritten), {arc.stat().st_size / 1e9:.3f} GB")
    log(f"content {set_digest(keys, digests, published)}")


def sha_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            h.update(chunk)
    return h.hexdigest()


# ---------------------------------------------------------------- 6. checks


def added_names(work):
    """Run in the parent and in every worker of `verify`."""
    WANT["added"] = {r["name"].casefold() for c in load_plan(work)["changes"].values() for r in c["add"]}


def verify_one(args):
    folder, out, key, tmp = args
    names = WANT["added"]
    if "new" not in WANT:
        WANT["set"], WANT["new"] = Set(folder), Set(out)
    new, old = WANT["new"], WANT["set"]
    c, packed = new.shards[key], new.packed(key)
    bad = []
    if hashlib.sha256(packed).hexdigest() != c["sha256"] or len(packed) != c["size"]:
        bad.append("packed bytes")
    raw = lzma.decompress(packed)
    if hashlib.sha256(raw).hexdigest() != c["raw_sha256"] or len(raw) != c["raw"]:
        bad.append("unpacked bytes")
    path = Path(tmp) / f"verify-{os.getpid()}.sqlite"
    db = open_blob(path, raw)
    changed = key not in old.shards or old.shards[key]["sha256"] != c["sha256"]
    if changed:
        if db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            bad.append("quick_check")
        db.execute("INSERT INTO place_fts(place_fts, rank) VALUES('integrity-check', 1)")
    ids = [i for (i,) in db.execute("SELECT id FROM place")]
    if len(ids) != c["places"]:
        bad.append("place count")
    near = [(pid, group_of(k, n, d), la / 1e7, lo / 1e7, ot, oid) for pid, k, n, d, la, lo, ot, oid in db.execute(
        "SELECT id, kind, name, detail, lat_e7, lon_e7, osm_type, osm_id FROM place WHERE kind IN (0, 3)") if n.casefold() in names]
    seen = collections.Counter(db.execute("SELECT osm_type, osm_id, kind FROM place"))
    digest = content_digest(db) if changed else None
    db.close()
    path.unlink()
    return key, bad, ids, near, sum(v - 1 for v in seen.values() if v > 1), digest


def verify(folder, work, out, jobs=None):
    added = [r for c in load_plan(work)["changes"].values() for r in c["add"]]
    new, old = Set(out), Set(folder)
    seen = bytearray(1 << 26)
    bad, near, dup_ids, digests, total = [], collections.defaultdict(list), 0, {}, 0
    with Pool(int(jobs) if jobs else None, added_names, (work,)) as pool:
        for n, (key, problems, ids, rows, dups, digest) in enumerate(
                pool.imap_unordered(verify_one, [(folder, out, k, work) for k in sorted(new.shards)], chunksize=4), 1):
            bad += [(key, x) for x in problems]
            for i in ids:
                if seen[i]:
                    bad.append((key, f"id {i} twice"))
                seen[i] = 1
            total += len(ids)
            for pid, g, lat, lon, ot, oid in rows:
                near[g].append((pid, lat, lon, ot, oid))
            dup_ids += dups
            if digest:
                digests[key] = digest
            if n % 200 == 0 or n == len(new.shards):
                log(f"checked {n}/{len(new.shards)} shards, {len(bad)} problems")
    doubled = []
    for r in added:
        for pid, lat, lon, ot, oid in near[group_of(r["kind"], r["name"], r["detail"])]:
            if pid != r["id"] and metres(r["lat"], r["lon"], lat, lon) < SAME_PLACE_M:
                doubled.append((r["name"], r["detail"], r["ot"], r["oid"], ot, oid))
    for f in new.manifest["files"]:
        if sha_file(Path(out) / f["name"]) != f["sha256"] or (Path(out) / f["name"]).stat().st_size != f["size"]:
            bad.append(("file", f["name"]))
    missing = set(old.shards) - set(new.shards)
    nested = [k for k in new.shards for z in range(8, k[0]) if (z, k[1] >> (k[0] - z), k[2] >> (k[0] - z)) in new.shards]
    from pmtiles.tile import zxy_to_tileid
    print(json.dumps({
        "content": set_digest(sorted(new.shards, key=lambda k: zxy_to_tileid(*k)), digests, old),
        "shards_before": len(old.shards), "shards_after": len(new.shards), "shards_rewritten": len(digests), "shards_missing": len(missing),
        "shards_inside_another": len(nested), "places_before": sum(c["places"] for c in old.manifest["shards"]), "places_after": total,
        "address_points_after": sum(c["address_points"] for c in new.manifest["shards"]),
        "bytes_before": old.manifest["files"][0]["size"], "bytes_after": new.manifest["files"][0]["size"],
        "largest_shard_raw": max(c["raw"] for c in new.manifest["shards"]),
        "added_rows_with_a_twin_nearby": len(doubled), "same_osm_id_twice_in_a_shard": dup_ids, "problems": len(bad),
        "first_twins": doubled[:10], "first_problems": [str(b) for b in bad[:10]]}, indent=1))
    sys.exit(bool(bad or missing or nested))


if __name__ == "__main__":
    cmd, a = sys.argv[1], sys.argv[2:]
    {"candidates": candidates, "overture": overture, "scan": scan, "plan": plan, "apply": apply, "verify": verify}[cmd](*a)
