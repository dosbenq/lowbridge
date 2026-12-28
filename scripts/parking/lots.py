"""The app's lot table (docs/interfaces/parking.md): for US car parks, whether OpenStreetMap says garage, fee or who may park.

Needs the same tag extract as curbs.py, made with 'nwr/amenity=parking' as well. A car park drawn as an area has no position of its
own in that extract, so a second pass over the source fetches one corner of each:

  python -I scripts/parking/lots.py corners parking.osm.pbf corners.txt
  curl .../planet.osm.pbf | osmium getid -F pbf -i corners.txt -o corners.osm.pbf -
  python -I scripts/parking/lots.py build parking.osm.pbf corners.osm.pbf walk.pmtiles app/Walk/Sources/LowbridgeWalk/lots.bin

A lot counts as US when the published walking tiles have a tile there. Contains data (c) OpenStreetMap contributors (ODbL).
"""
import importlib.util
import math
import sys
from collections import Counter
from pathlib import Path

GARAGE, UNDERGROUND = 1, 2
FEE, CUSTOMERS, PRIVATE = 4, 8, 16

spec = importlib.util.spec_from_file_location("curbs", Path(__file__).with_name("curbs.py"))
curbs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(curbs)


def encode(tags):
    """A car park's tags -> the table's byte, or 0 when they say nothing the app shows."""
    if tags.get("amenity") != "parking":
        return 0
    byte = {"multi-storey": GARAGE, "underground": UNDERGROUND}.get(tags.get("parking"), 0)
    if tags.get("fee") not in (None, "no", "unknown"):
        byte |= FEE
    access = tags.get("access")
    if access in ("customers",):
        byte |= CUSTOMERS
    elif access in ("private", "no", "permit", "employees", "residents", "delivery"):
        byte |= PRIVATE
    return byte


def key(kind, osm_id):
    """One number for a node, way or relation (their ids overlap)."""
    return osm_id * 4 + {"n": 0, "w": 1, "r": 2}[kind]


def corners(tagged, out):
    import osmium

    wanted = set()
    for o in osmium.FileProcessor(tagged, osmium.osm.WAY):
        if len(o.nodes) and encode(dict(o.tags)):
            wanted.add(o.nodes[0].ref)
    with open(out, "w") as f:
        f.writelines(f"n{i}\n" for i in sorted(wanted))
    print("car park areas that need a corner:", len(wanted))


def build(tagged, corner_file, walk_pmtiles, out):
    import osmium
    from pmtiles.reader import MmapSource, all_tiles

    with open(walk_pmtiles, "rb") as f:
        us = {(x, y) for (_, x, y), _data in all_tiles(MmapSource(f))}

    def in_us(lat, lon):
        n = 1 << 12
        x = int((lon + 180) / 360 * n)
        y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
        return (x, y) in us

    at = {o.id: (o.location.lat, o.location.lon) for o in osmium.FileProcessor(corner_file, osmium.osm.NODE) if o.location.valid()}
    table, seen = {}, Counter()
    for o in osmium.FileProcessor(tagged, osmium.osm.NODE | osmium.osm.WAY):
        byte = encode(dict(o.tags))
        if not byte:
            continue
        if o.is_node():
            where, k = (o.location.lat, o.location.lon) if o.location.valid() else None, key("n", o.id)
        else:
            where, k = at.get(o.nodes[0].ref) if len(o.nodes) else None, key("w", o.id)
        if where and abs(where[0]) < 85 and in_us(*where):
            table[k] = byte
            seen["garage"] += bool(byte & GARAGE)
            seen["underground"] += bool(byte & UNDERGROUND)
            seen["fee"] += bool(byte & FEE)
            seen["customers"] += bool(byte & CUSTOMERS)
            seen["private"] += bool(byte & PRIVATE)
    data = curbs.pack(table)
    with open(out, "wb") as f:
        f.write(data)
    print("US car parks with something to say:", len(table), dict(seen), "->", len(data), "bytes")


if __name__ == "__main__":
    {"corners": corners, "build": build}[sys.argv[1]](*sys.argv[2:])
