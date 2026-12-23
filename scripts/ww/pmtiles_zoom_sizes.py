"""NAV-8b: per-zoom size breakdown of a PMTiles archive from its directories only (HTTP range reads; the tile data is not downloaded).

  uv run --with pmtiles python scripts/ww/pmtiles_zoom_sizes.py URL OUT.json

Walks the root and leaf directories, sums tile bytes per zoom (each distinct offset counted once: run-length and shared tiles are not
double counted), and for the highest zoom keeps the bytes per z10 ancestor so "drop z14 outside the biggest areas" can be costed.
"""
import json, sys, urllib.request
from collections import defaultdict
from pmtiles.tile import deserialize_header, deserialize_directory, tileid_to_zxy, Compression
import gzip


def get(url, off, n):
    req = urllib.request.Request(url, headers={"User-Agent": "curl/8", "Range": f"bytes={off}-{off + n - 1}"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def main(url, out, anc=10):
    h = deserialize_header(get(url, 0, 127))
    comp = h["internal_compression"]
    dec = (lambda b: gzip.decompress(b)) if comp == Compression.GZIP else (lambda b: b)
    root = deserialize_directory(get(url, h["root_offset"], h["root_length"]))
    per_zoom = defaultdict(lambda: [0, 0])      # zoom -> [tiles, bytes]
    seen = set()
    top = defaultdict(int)                       # z`anc` ancestor of a max-zoom tile -> bytes
    zmax = h["max_zoom"]
    leafs = 0
    for e in root:
        if e.run_length == 0:
            d = deserialize_directory(get(url, h["leaf_directory_offset"] + e.offset, e.length))
            leafs += 1
            ents = d
        else:
            ents = [e]
        for t in ents:
            first = t.offset not in seen
            seen.add(t.offset)
            for i in range(t.run_length):
                z, x, y = tileid_to_zxy(t.tile_id + i)
                per_zoom[z][0] += 1
                if first and i == 0:
                    per_zoom[z][1] += t.length
                    if z == zmax:
                        top[(x >> (z - anc), y >> (z - anc))] += t.length
        if e.run_length == 0 and leafs % 200 == 0:
            print("leaf", leafs, file=sys.stderr, flush=True)
    res = {"header": {k: (v if isinstance(v, (int, float)) else str(v)) for k, v in h.items()},
           "zoom": {str(z): {"tiles": v[0], "bytes": v[1]} for z, v in sorted(per_zoom.items())},
           "top_ancestor_zoom": anc, "top": sorted(([k[0], k[1], b] for k, b in top.items()), key=lambda r: -r[2])}
    json.dump(res, open(out, "w"))
    tot = sum(v[1] for v in per_zoom.values())
    for z, v in sorted(per_zoom.items()):
        print(f"z{z:2d} {v[0]:>12,} tiles {v[1] / 1e6:>9.1f} MB {100 * v[1] / tot:5.1f} %")
    print(f"total {tot / 1e9:.3f} GB of tile data, file {h['tile_data_length'] / 1e9:.3f}, {leafs} leaf dirs")


main(sys.argv[1], sys.argv[2])
