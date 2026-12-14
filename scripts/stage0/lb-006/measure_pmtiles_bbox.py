"""Measure bytes of a bbox sub-extract of a remote PMTiles archive via HTTP range reads (no download of tiles).
Usage: uv run --with pmtiles python measure_pmtiles_bbox.py URL W S E N
Sums unique tile payload bytes per zoom, as `pmtiles extract --bbox` would copy (plus small dir overhead)."""
import sys, math, bisect, urllib.request, json
from concurrent.futures import ThreadPoolExecutor
from pmtiles.tile import deserialize_header, deserialize_directory, zxy_to_tileid, Compression
import gzip
url = sys.argv[1]; W,S,E,N = map(float, sys.argv[2:6])
def rng(off, n):
    r = urllib.request.Request(url, headers={"Range": f"bytes={off}-{off+n-1}"})
    for _ in range(4):
        try: return urllib.request.urlopen(r, timeout=60).read()
        except Exception as e: err = e
    raise err
h = deserialize_header(rng(0,127))
print({k: h[k] for k in ("min_zoom","max_zoom","tile_compression","internal_compression","addressed_tiles_count","tile_contents_count")})
def getdir(off, ln):
    b = rng(off, ln)
    return deserialize_directory(b)
root = getdir(h["root_offset"], h["root_length"])
cache = {}
def leafdir(e):
    k = e.offset
    if k not in cache: cache[k] = getdir(h["leaf_directory_offset"]+e.offset, e.length)
    return cache[k]
def ll2t(lon, lat, z):
    n = 2**z; x = int((lon+180)/360*n)
    lr = math.radians(lat); y = int((1-math.asinh(math.tan(lr))/math.pi)/2*n)
    return min(max(x,0),n-1), min(max(y,0),n-1)
def lookup(dirs_ids_cache, tid):
    d = root
    for _ in range(4):
        ids = [e.tile_id for e in d]
        i = bisect.bisect_right(ids, tid)-1
        if i < 0: return None
        e = d[i]
        if e.run_length > 0:
            return e if tid < e.tile_id + e.run_length else None
        d = leafdir(e)
    return None
per = {}
for z in range(0, h["max_zoom"]+1):
    x0,y1 = ll2t(W,S,z); x1,y0 = ll2t(E,N,z)
    tids = sorted(zxy_to_tileid(z,x,y) for x in range(x0,x1+1) for y in range(y0,y1+1))
    # prefetch leaves in parallel
    leaves = {}
    for tid in tids[::max(1,len(tids)//2000)] + tids[-1:]:
        ids=[e.tile_id for e in root]; i=bisect.bisect_right(ids,tid)-1
        if i>=0 and root[i].run_length==0: leaves[root[i].offset]=root[i]
    with ThreadPoolExecutor(16) as ex: list(ex.map(leafdir, leaves.values()))
    seen = {}; n=0
    for tid in tids:
        e = lookup(None, tid)
        if e: seen[e.offset] = e.length; n+=1
    per[z] = (len(tids), n, sum(seen.values()))
    print(z, per[z], flush=True)
tot = 0
for z,(a,b,s) in per.items():
    tot += s; print(f"z{z}: tiles_in_bbox={a} present={b} MB={s/1e6:.2f} cumMB={tot/1e6:.2f}")
json.dump(per, open("pmtiles_bbox_result.json","w"))
