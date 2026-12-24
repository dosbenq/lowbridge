"""Walking tiles: the footpaths, sidewalks, crossings, steps and streets a person can walk, cut into zoom-12 tiles for the app's walking
router (app/Walk). Format: docs/interfaces/walk.md.

  uv run python scripts/walk/walk_tiles.py extract --work data/walk --jobs 2 data/walk/dl/*.osm.pbf   # raw extracts (not the car-filtered ones)
  uv run python scripts/walk/walk_tiles.py tiles   --work data/walk --jobs 4
  uv run --with pmtiles python scripts/walk/walk_tiles.py pack --work data/walk --out data/walk/pack

`extract` reads each OSM file once and writes the walkable ways by zoom-6 block. `tiles` builds one block at a time, so the whole US never
has to be in memory; a way that two state extracts both hold is kept once.
"""
import argparse
import gzip
import json
import lzma
import math
import pickle
import shutil
import sys
import time
from array import array
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import osmium

ZOOM = 12
BLOCK_Z = 6
MAGIC = b"LBWK"
VERSION = 1

# way kinds (walk.md)
FOOTWAY, SIDEWALK, CROSSING, PATH, STEPS, PEDESTRIAN, CYCLEWAY, TRACK, LIVING, RESIDENTIAL, SERVICE, UNCLASSIFIED, TERTIARY, SECONDARY, PRIMARY, TRUNK = range(16)
ROAD_KINDS = {"living_street": LIVING, "residential": RESIDENTIAL, "service": SERVICE, "unclassified": UNCLASSIFIED, "road": UNCLASSIFIED,
              "tertiary": TERTIARY, "secondary": SECONDARY, "primary": PRIMARY, "trunk": TRUNK}
PATH_KINDS = {"footway": FOOTWAY, "path": PATH, "steps": STEPS, "pedestrian": PEDESTRIAN, "cycleway": CYCLEWAY, "track": TRACK, "bridleway": PATH}
FIRST_ROAD = LIVING

# way bits: 0-1 sidewalk of a street
SW_UNKNOWN, SW_YES, SW_NO, SW_SEPARATE = range(4)
B_UNPAVED, B_LIT, B_UNLIT, B_BRIDGE, B_TUNNEL, B_MARKED, B_SIGNALS, B_MINOR = (1 << i for i in range(2, 10))

# node bits
N_CROSSING, N_SIGNALS, N_MARKED, N_UNMARKED, N_STOP, N_BLOCKED = (1 << i for i in range(6))

ALLOWED = {"yes", "designated", "permissive", "destination"}
UNPAVED = {"unpaved", "gravel", "fine_gravel", "dirt", "earth", "ground", "grass", "sand", "mud", "woodchips", "pebblestone", "compacted"}
MARKINGS = {"zebra", "marked", "uncontrolled", "traffic_signals"}


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


# ---------------------------------------------------------------- tags

def walkable(t):
    """Way tags -> (kind, bits) for a way a person may walk, or None."""
    hw = t.get("highway")
    if not hw:
        return None
    base = hw[:-5] if hw.endswith("_link") else hw
    kind = ROAD_KINDS.get(base)
    if kind is None:
        kind = PATH_KINDS.get(base)
    if kind is None:
        return None  # motorways, construction, proposed, indoor corridors, platforms
    foot = t.get("foot")
    if foot in ("no", "private", "use_sidepath"):
        return None
    if foot not in ALLOWED and t.get("access") in ("no", "private"):
        return None
    if t.get("motorroad") == "yes" and foot not in ALLOWED:
        return None
    bits = 0
    if kind >= FIRST_ROAD:
        bits = sidewalk(t)
        if t.get("service") in ("driveway", "parking_aisle", "drive-through"):
            bits |= B_MINOR
    else:
        part = t.get("footway") or t.get("cycleway") or t.get("path")
        if part == "sidewalk" and kind != STEPS:
            kind = SIDEWALK
        elif part == "crossing" and kind != STEPS:
            kind = CROSSING
            markings = t.get("crossing:markings")
            if t.get("crossing") == "traffic_signals" or t.get("crossing:signals") == "yes":
                bits |= B_SIGNALS | B_MARKED
            elif (markings and markings != "no") or t.get("crossing") in MARKINGS:
                bits |= B_MARKED
    if t.get("surface") in UNPAVED or (kind in (PATH, TRACK) and "surface" not in t):
        bits |= B_UNPAVED
    if t.get("lit") == "no":
        bits |= B_UNLIT
    elif t.get("lit") not in (None, "disused"):
        bits |= B_LIT
    if t.get("bridge", "no") != "no":
        bits |= B_BRIDGE
    if t.get("tunnel", "no") != "no":
        bits |= B_TUNNEL
    return kind, bits


def sidewalk(t):
    """What the map says about a street's sidewalk. `separate`: it is drawn as its own way."""
    both = t.get("sidewalk:both")
    values = [t.get("sidewalk"), both, t.get("sidewalk:left"), t.get("sidewalk:right")]
    if any(v in ("yes", "both", "left", "right") for v in values):
        return SW_YES
    if "separate" in values or t.get("foot") == "use_sidepath":
        return SW_SEPARATE
    if t.get("sidewalk") in ("no", "none") or both == "no" or (t.get("sidewalk:left") == "no" and t.get("sidewalk:right") == "no"):
        return SW_NO
    return SW_UNKNOWN


def node_bits(t):
    """Node tags -> bits: what a walker meets there."""
    bits = 0
    hw = t.get("highway")
    if hw == "crossing":
        bits |= N_CROSSING
        crossing, markings = t.get("crossing"), t.get("crossing:markings")
        if crossing == "traffic_signals" or t.get("crossing:signals") == "yes":
            bits |= N_SIGNALS | N_MARKED
        elif (markings and markings != "no") or crossing in MARKINGS:
            bits |= N_MARKED
        elif crossing == "unmarked" or markings == "no":
            bits |= N_UNMARKED
    elif hw == "traffic_signals":
        bits |= N_SIGNALS
    elif hw == "stop":
        bits |= N_STOP
    if "barrier" in t and t.get("foot") not in ALLOWED:
        if t.get("foot") in ("no", "private") or t.get("access") in ("no", "private"):
            bits |= N_BLOCKED
    return bits


# ---------------------------------------------------------------- tile maths

def tile_xy(lat, lon, z):
    n = 1 << z
    x = int((lon + 180) / 360 * n)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
    return min(max(x, 0), n - 1), min(max(y, 0), n - 1)


def tile_xy_np(lat_e6, lon_e6, z):
    n = 1 << z
    x = ((lon_e6 / 1e6 + 180) / 360 * n).astype(np.int64)
    y = ((1 - np.arcsinh(np.tan(np.radians(lat_e6 / 1e6))) / math.pi) / 2 * n).astype(np.int64)
    return np.clip(x, 0, n - 1), np.clip(y, 0, n - 1)


# ---------------------------------------------------------------- extract

def extract_one(src, work):
    """One OSM file -> <work>/blocks/<bx>_<by>/<name>.pkl: the walkable ways with a node in that zoom-6 block."""
    src, work = Path(src), Path(work)
    name = src.name.replace(".osm.pbf", "")
    done = work / "blocks" / f"{name}.done"
    if done.exists():
        return name, json.loads(done.read_text())
    t0 = time.time()
    flags = {}
    blocks = defaultdict(list)
    cnt = Counter()
    fp = osmium.FileProcessor(str(src), osmium.osm.NODE | osmium.osm.WAY).with_locations("flex_mem")
    for o in fp:
        if o.is_node():
            if len(o.tags):
                bits = node_bits(o.tags)
                if bits:
                    flags[o.id] = bits
            continue
        if "highway" not in o.tags:
            continue
        t = dict(o.tags)
        kind = walkable(t)
        if kind is None or len(o.nodes) < 2:
            continue
        ids, lats, lons = array("q"), array("i"), array("i")
        for nd in o.nodes:
            if nd.location.valid():  # a way cut at the edge of an extract keeps the part that is in it
                ids.append(nd.ref)
                lats.append(round(nd.location.lat * 1e6))
                lons.append(round(nd.location.lon * 1e6))
        if len(ids) < 2:
            continue
        label = t.get("name") or t.get("ref", "")
        rec = (o.id, kind[0], kind[1], label, ids, lats, lons, array("B", (flags.get(i, 0) for i in ids)))
        seen = set()
        for lat, lon in zip(lats, lons):
            x, y = tile_xy(lat / 1e6, lon / 1e6, BLOCK_Z)
            if (x, y) not in seen:
                seen.add((x, y))
                blocks[(x, y)].append(rec)
        cnt["ways"] += 1
        cnt["kind_%d" % kind[0]] += 1
    for (x, y), recs in blocks.items():
        d = work / "blocks" / f"{x}_{y}"
        d.mkdir(parents=True, exist_ok=True)
        with gzip.open(d / f"{name}.pkl.gz", "wb", compresslevel=1) as f:  # the whole US does not fit uncompressed beside everything else
            pickle.dump(recs, f, protocol=5)
    info = dict(cnt, seconds=round(time.time() - t0))
    done.parent.mkdir(parents=True, exist_ok=True)
    done.write_text(json.dumps(info))
    return name, info


# ---------------------------------------------------------------- street names for sidewalks

GRID = 500  # micro-degrees: about 55 m north to south


def borrow_names(ways):
    """An unnamed sidewalk takes the name of the street it runs beside. A crossing is named for the street it crosses, or not at all."""
    at_node = defaultdict(list)  # node -> names of named streets through it
    segs = defaultdict(list)  # grid square -> (ax, ay, bx, by, name) in metres-like units
    for w in ways:
        _, kind, _, name, ids, lats, lons, _ = w
        if kind < FIRST_ROAD or not name:
            continue
        for i in ids:
            at_node[i].append(name)
        for k in range(len(ids) - 1):
            seg = (lats[k], lons[k], lats[k + 1], lons[k + 1], name)
            for gy in range(min(seg[0], seg[2]) // GRID, max(seg[0], seg[2]) // GRID + 1):
                for gx in range(min(seg[1], seg[3]) // GRID, max(seg[1], seg[3]) // GRID + 1):
                    segs[(gy, gx)].append(seg)
    out, borrowed = [], Counter()
    for w in ways:
        wid, kind, bits, name, ids, lats, lons, fl = w
        if kind == CROSSING:
            # its own name, when it has one, is the trail or path it belongs to: what the walker crosses is the street
            names = Counter(n for i in ids for n in at_node.get(i, ()))
            name = names.most_common(1)[0][0] if names else ""
            borrowed["crossing"] += bool(names)
        elif not name and kind == SIDEWALK:
            name = beside(lats, lons, segs)
            borrowed["sidewalk"] += bool(name)
        out.append((wid, kind, bits, name, ids, lats, lons, fl))
    return out, borrowed


def beside(lats, lons, segs, reach_m=25.0, max_angle=25.0):
    """The name of the street running parallel within `reach_m` of most of this line, or ""."""
    votes, total = Counter(), 0.0
    k_lon = 0.111320 * math.cos(math.radians(lats[0] / 1e6))  # metres per micro-degree of longitude
    k_lat = 0.111320
    for k in range(len(lats) - 1):
        dy, dx = (lats[k + 1] - lats[k]) * k_lat, (lons[k + 1] - lons[k]) * k_lon
        length = math.hypot(dx, dy)
        if length == 0:
            continue
        total += length
        my, mx = (lats[k] + lats[k + 1]) // 2, (lons[k] + lons[k + 1]) // 2
        best, best_d = "", reach_m
        for gy in (my // GRID - 1, my // GRID, my // GRID + 1):
            for gx in (mx // GRID - 1, mx // GRID, mx // GRID + 1):
                for ay, ax, by, bx, name in segs.get((gy, gx), ()):
                    ux, uy = (bx - ax) * k_lon, (by - ay) * k_lat
                    n2 = ux * ux + uy * uy
                    if n2 == 0 or abs(ux * dx + uy * dy) < math.cos(math.radians(max_angle)) * length * math.sqrt(n2):
                        continue
                    px, py = (mx - ax) * k_lon, (my - ay) * k_lat
                    s = max(0.0, min(1.0, (px * ux + py * uy) / n2))
                    d = math.hypot(px - s * ux, py - s * uy)
                    if d < best_d:
                        best, best_d = name, d
        if best:
            votes[best] += length
    if not votes:
        return ""
    name, length = votes.most_common(1)[0]
    return name if length >= 0.5 * total else ""


# ---------------------------------------------------------------- tile encoding

def varints(values):
    """Unsigned LEB128 of a non-negative int64 array, as bytes."""
    v = np.asarray(values, dtype=np.uint64)
    if not v.size:
        return b""
    n = np.ones(v.size, dtype=np.int64)
    for k in range(1, 10):
        n += (v >> np.uint64(7 * k)) > 0
    ends = np.cumsum(n)
    out = np.empty(int(ends[-1]), dtype=np.uint8)
    starts = ends - n
    for k in range(int(n.max())):
        m = n > k
        byte = (v[m] >> np.uint64(7 * k)).astype(np.uint8) & 0x7F
        byte |= np.where(n[m] > k + 1, 0x80, 0).astype(np.uint8)
        out[starts[m] + k] = byte
    return out.tobytes()


def zigzag(values):
    v = np.asarray(values, dtype=np.int64)
    return ((v << 1) ^ (v >> 63)).astype(np.uint64)


def deltas(values):
    v = np.asarray(values, dtype=np.int64)
    return zigzag(np.diff(v, prepend=0))


def encode_tile(pieces):
    """`pieces`: (way id, kind, bits, name, ids, lats, lons, node flags) runs owned by one tile -> the tile's bytes (before xz)."""
    strings = {"": 0}
    node_at, nid, nlat, nlon, nfl, refs, lens = {}, [], [], [], [], [], []
    wid, kinds, wbits, wname = [], [], [], []
    for way, kind, bits, name, ids, lats, lons, fl in pieces:
        for i, lat, lon, f in zip(ids, lats, lons, fl):
            j = node_at.get(i)
            if j is None:
                j = node_at[i] = len(nid)
                nid.append(i)
                nlat.append(lat)
                nlon.append(lon)
                nfl.append(f)
            refs.append(j)
        wid.append(way)
        kinds.append(kind)
        wbits.append(bits)
        wname.append(strings.setdefault(name, len(strings)))
        lens.append(len(ids))
    text = [s.encode()[:1000] for s in strings]
    return b"".join((
        MAGIC, bytes([VERSION]),
        varints([len(text)]), varints([len(s) for s in text]), b"".join(text),
        varints([len(nid)]), varints(deltas(nid)), varints(deltas(nlat)), varints(deltas(nlon)), bytes(nfl),
        varints([len(wid)]), varints(deltas(wid)), bytes(kinds), varints(wbits), varints(wname), varints(lens), varints(deltas(refs)),
    ))


def split_by_tile(way):
    """A way -> {(x, y): runs}. A segment belongs to the tile of its first node; a run keeps the far node of its last segment."""
    wid, kind, bits, name, ids, lats, lons, fl = way
    x, y = tile_xy_np(np.asarray(lats[:-1], dtype=np.float64), np.asarray(lons[:-1], dtype=np.float64), ZOOM)
    key = x * (1 << ZOOM) + y
    cuts = [0, *(np.flatnonzero(np.diff(key)) + 1).tolist(), len(key)]
    for a, b in zip(cuts, cuts[1:]):
        yield (int(x[a]), int(y[a])), (wid, kind, bits, name, ids[a:b + 1], lats[a:b + 1], lons[a:b + 1], fl[a:b + 1])


def build_block(block_dir, out, drop=False):
    """One zoom-6 block -> its zoom-12 `.walk.xz` tiles. `drop` deletes the block's inputs once its tiles are written."""
    block_dir, out = Path(block_dir), Path(out)
    bx, by = (int(v) for v in block_dir.name.split("_"))
    mark = out / "done" / block_dir.name
    if mark.exists():
        return block_dir.name, json.loads(mark.read_text())
    ways = {}
    for f in sorted(block_dir.glob("*.pkl.gz")):
        with gzip.open(f, "rb") as fh:
            for rec in pickle.load(fh):
                have = ways.get(rec[0])
                if have is None or len(rec[4]) > len(have[4]):  # two extracts: keep the fuller copy
                    ways[rec[0]] = rec
    named, borrowed = borrow_names([ways[k] for k in sorted(ways)])
    tiles = defaultdict(list)
    shift = ZOOM - BLOCK_Z
    for way in named:
        for (x, y), piece in split_by_tile(way):
            if (x >> shift, y >> shift) == (bx, by):  # the neighbour block builds its own tiles from its own copy of this way
                tiles[(x, y)].append(piece)
    size = raw = 0
    for (x, y), pieces in tiles.items():
        data = encode_tile(pieces)
        packed = lzma.compress(data, preset=6, check=lzma.CHECK_CRC32)
        p = out / "tiles" / str(x) / f"{y}.walk.xz"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(packed)
        raw += len(data)
        size += len(packed)
    info = {"tiles": len(tiles), "ways": len(ways), "bytes": size, "raw": raw, "borrowed": dict(borrowed)}
    mark.parent.mkdir(parents=True, exist_ok=True)
    mark.write_text(json.dumps(info))
    if drop:
        shutil.rmtree(block_dir)
    return block_dir.name, info


def pack(work, out, drop=False):
    """All tiles -> <out>/walk.pmtiles. `drop` deletes each tile once the writer holds its bytes (short of disk)."""
    from pmtiles.tile import Compression, TileType, zxy_to_tileid
    from pmtiles.writer import Writer

    work, out = Path(work), Path(out)
    out.mkdir(parents=True, exist_ok=True)
    files = sorted(((int(p.parent.name), int(p.name.split(".")[0]), p) for p in (work / "tiles").glob("*/*.walk.xz")),
                   key=lambda r: zxy_to_tileid(ZOOM, r[0], r[1]))
    if not files:
        raise SystemExit("no tiles to pack")
    dest = out / "walk.pmtiles"
    with open(dest, "wb") as f:
        w = Writer(f)
        for x, y, p in files:
            w.write_tile(zxy_to_tileid(ZOOM, x, y), p.read_bytes())
            if drop:
                p.unlink()
        w.finalize({"tile_type": TileType.UNKNOWN, "tile_compression": Compression.NONE, "min_zoom": ZOOM, "max_zoom": ZOOM,
                    "min_lon_e7": -1800000000, "min_lat_e7": -850000000, "max_lon_e7": 1800000000, "max_lat_e7": 850000000,
                    "center_zoom": ZOOM, "center_lon_e7": 0, "center_lat_e7": 0},
                   {"format": "lowbridge-walk", "version": VERSION, "attribution": "© OpenStreetMap contributors"})
    return len(files), dest.stat().st_size


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["extract", "tiles", "pack"])
    ap.add_argument("inputs", nargs="*")
    ap.add_argument("--work", required=True)
    ap.add_argument("--out")
    ap.add_argument("--jobs", type=int, default=2)
    ap.add_argument("--drop", action="store_true", help="tiles, pack: delete inputs as soon as they are used (short of disk)")
    a = ap.parse_args(argv)
    work = Path(a.work)
    if a.cmd == "extract":
        with ProcessPoolExecutor(a.jobs) as ex:
            for name, info in ex.map(extract_one, a.inputs, [str(work)] * len(a.inputs)):
                log(name, info)
    elif a.cmd == "tiles":
        blocks = sorted(str(p) for p in (work / "blocks").iterdir() if p.is_dir())
        total = Counter()
        with ProcessPoolExecutor(a.jobs) as ex:
            for name, info in ex.map(build_block, blocks, [str(work)] * len(blocks), [a.drop] * len(blocks)):
                log(name, info)
                total.update({k: v for k, v in info.items() if k != "borrowed"})
        log("all blocks", dict(total), f"free disk {shutil.disk_usage(work).free / 1e9:.0f} GB")
    else:
        n, size = pack(work, a.out or work / "pack", a.drop)
        log(f"walk.pmtiles: {n} tiles, {size / 1e6:.1f} MB")


if __name__ == "__main__":
    sys.exit(main())
