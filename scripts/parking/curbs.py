"""The app's curb table (docs/interfaces/parking.md): what OpenStreetMap marks about parking on each US street, one byte per way.

  # 1. keep the ways with any parking tag (a planet or US extract; streams, so the planet need not be on disk)
  curl .../planet.osm.pbf | osmium tags-filter -F pbf -R -o parking.osm.pbf - 'w/parking:*'
  # 2. keep those that are US streets, using the published walking tiles for which ways are in the US
  uv run --with osmium --with pmtiles --with numpy python -I scripts/parking/curbs.py parking.osm.pbf walk.pmtiles \\
      app/Walk/Sources/LowbridgeWalk/curbs.bin

Contains data (c) OpenStreetMap contributors (ODbL).
"""
import lzma
import sys
from collections import Counter

UNKNOWN, PARKING, NONE = 0, 1, 2
PAID, LIMIT, PERMIT, SOMETIMES = 16, 32, 64, 128

# the position values of `parking:<side>` and the old `parking:lane:<side>`
THERE = {"yes", "lane", "street_side", "on_kerb", "half_on_kerb", "shoulder", "separate", "parallel", "diagonal", "perpendicular", "marked",
         "painted_area_only"}
BARRED = {"no", "no_parking", "no_stopping", "no_standing", "loading_only", "charging_only", "fire_lane"}
PERMIT_ACCESS = {"private", "residents", "permit", "customers", "no", "employees", "disabled"}


def side(tags, name):
    """One side's (position, flags) from a way's tags; `name` is left or right, and `both` speaks for either."""
    def get(prefix, suffix=""):
        v = tags.get(f"{prefix}:{name}{suffix}")
        return v if v is not None else tags.get(f"{prefix}:both{suffix}")

    pos, flags = UNKNOWN, 0
    where = get("parking") or get("parking:lane")
    if where in THERE:
        pos = PARKING
    elif where in BARRED:
        pos = NONE
    for rule in (get("parking", ":restriction"), get("parking:condition")):
        if rule in BARRED:
            pos = NONE
        elif rule == "ticket":
            flags |= PAID
        elif rule == "disc":
            flags |= LIMIT
        elif rule == "residents":
            flags |= PERMIT
    if get("parking", ":fee") == "yes" or get("parking", ":fee:conditional"):
        flags |= PAID
    if get("parking", ":maxstay") not in (None, "no", "unlimited", "none") or get("parking", ":maxstay:conditional"):
        flags |= LIMIT
    if get("parking", ":access") in PERMIT_ACCESS or get("parking", ":zone"):
        flags |= PERMIT
    if get("parking", ":restriction:conditional") or get("parking:condition", ":time_interval") or get("parking", ":access:conditional"):
        flags |= SOMETIMES
    return pos, flags


def encode(tags):
    """A way's tags -> the table's byte, or 0 when they say nothing the app uses."""
    lp, lf = side(tags, "left")
    rp, rf = side(tags, "right")
    return lp | (rp << 2) | lf | rf


def varint(n, out):
    while n >= 0x80:
        out.append(n & 0x7F | 0x80)
        n >>= 7
    out.append(n)


def pack(table):
    """{way id: byte} -> the file's bytes."""
    out = bytearray(b"LBPK\x01")
    varint(len(table), out)
    last = 0
    for way in sorted(table):
        varint(way - last, out)
        out.append(table[way])
        last = way
    return bytes(out)


def us_streets(walk_pmtiles):
    """Ids of every street (living street to trunk) in the published walking tiles, which cover the US and nothing else."""
    import numpy as np
    from pmtiles.reader import MmapSource, all_tiles

    def numbers(buf, ends, at, k):
        if k == 0:
            return np.zeros(0, np.int64), at
        e = ends[np.searchsorted(ends, at):][:k]
        stop = int(e[-1]) + 1
        starts = np.concatenate(([0], e[:-1] + 1 - at))
        shift = (np.arange(stop - at) - np.repeat(starts, e - at - starts + 1)) * 7
        return np.add.reduceat((buf[at:stop].astype(np.int64) & 0x7F) << shift, starts), stop

    found = []
    with open(walk_pmtiles, "rb") as f:
        for _, data in all_tiles(MmapSource(f)):
            buf = np.frombuffer(lzma.decompress(data), np.uint8)
            ends = np.flatnonzero(buf < 0x80)
            (n,), at = numbers(buf, ends, 5, 1)
            lengths, at = numbers(buf, ends, at, int(n))
            (nodes,), at = numbers(buf, ends, at + int(lengths.sum()), 1)
            for _ in range(3):
                _, at = numbers(buf, ends, at, int(nodes))
            (ways,), at = numbers(buf, ends, at + int(nodes), 1)
            z, at = numbers(buf, ends, at, int(ways))
            ids = np.cumsum((z >> 1) ^ -(z & 1))
            found.append(ids[buf[at:at + int(ways)] >= 8])
    return np.unique(np.concatenate(found))


def main(tagged, walk_pmtiles, out):
    import numpy as np
    import osmium

    table = {}
    for o in osmium.FileProcessor(tagged, osmium.osm.WAY):
        byte = encode(dict(o.tags))
        if byte:
            table[o.id] = byte
    print("ways anywhere with marked parking:", len(table))
    streets = us_streets(walk_pmtiles)
    ids = np.fromiter(table, np.int64, len(table))
    us = ids[np.isin(ids, streets, assume_unique=True)]
    table = {int(i): table[int(i)] for i in us}
    sides = Counter()
    for b in table.values():
        sides["some parking"] += b & 3 == PARKING or (b >> 2) & 3 == PARKING
        sides["both sides barred"] += b & 3 == NONE and (b >> 2) & 3 == NONE
        sides["paid"] += bool(b & PAID)
        sides["time limit"] += bool(b & LIMIT)
        sides["permit"] += bool(b & PERMIT)
    print(f"US streets: {len(streets)}; with marked parking: {len(table)} ({100 * len(table) / len(streets):.2f}%)", dict(sides))
    data = pack(table)
    with open(out, "wb") as f:
        f.write(data)
    print("wrote", out, len(data), "bytes")


if __name__ == "__main__":
    main(*sys.argv[1:4])
