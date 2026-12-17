"""WW-20: copy the cells around a trip from a published set into a folder, so `lowbridge-cells route` can drive on them.

  uv run --with pmtiles python scripts/ww/fetch_cells.py <base url>/cells/<version> out/ 41.8781,-87.6298 43.0389,-87.9065 [--km 40]

The points are the trip's ends and, for a road that bends away from the straight line, places along it. Takes the `local` cells within
--km of the line through the points and the `mid` and `hw` cells over the box around them, by range requests into the level's PMTiles
file (as the app reads them), and checks every cell against the sha256 in the published cells.json. A route can ask for a cell beyond
these (a border edge of a ferry, for one); `lowbridge-cells route` then stops with its name, and `--cell local/10/266/375` adds it.
"""
import argparse
import hashlib
import json
import math
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from pathlib import Path

import numpy as np
from pmtiles.reader import Reader

sys.path.insert(0, str(Path(__file__).resolve().parent))
from graph_cells import tile_xy  # noqa: E402

UA = {"User-Agent": "lowbridge-cells-check"}


def get(url, offset=None, length=None):
    h = dict(UA)
    if offset is not None:
        h["Range"] = f"bytes={offset}-{offset + length - 1}"
    for attempt in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=60) as r:
                return r.read()
        except OSError:
            if attempt == 3:
                raise SystemExit(f"could not read {url.rsplit('/', 1)[-1]}") from None


def wanted(points, km, index):
    have = {(c["level"], c["x"], c["y"]): c for c in index["cells"]}
    keys = set()
    pts = []
    for (a, b), (c, d) in zip(points, points[1:] or points):
        n = max(2, int(math.hypot((c - a) * 111, (d - b) * 90) / 5))
        pts += [(a + (c - a) * t, b + (d - b) * t) for t in np.linspace(0, 1, n)]
    z = index["levels"]["local"]["zoom"]
    for la, lo in pts:
        dla, dlo = km / 110.574, km / (111.32 * math.cos(math.radians(la)))
        (x0, x1), (y0, y1) = tile_xy(np.array([la + dla, la - dla]), np.array([lo - dlo, lo + dlo]), z)
        keys |= {("local", x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
    lats, lons = [p[0] for p in points], [p[1] for p in points]
    for level in ("mid", "hw"):
        z = index["levels"][level]["zoom"]
        (x0, x1), (y0, y1) = tile_xy(np.array([max(lats) + .25, min(lats) - .25]), np.array([min(lons) - .25, max(lons) + .25]), z)
        keys |= {(level, x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)}
    return [have[k] for k in sorted(keys) if k in have]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("base"); p.add_argument("out"); p.add_argument("points", nargs="+"); p.add_argument("--km", type=float, default=40)
    p.add_argument("--cell", action="append", default=[], help="a cell key to fetch as well")
    a = p.parse_args()
    base, out = a.base.rstrip("/"), Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    index_file = out / "cells.json"
    if not index_file.exists():
        index_file.write_bytes(get(f"{base}/cells.json"))
    index = json.loads(index_file.read_text())
    rows = wanted([tuple(float(v) for v in s.split(",")) for s in a.points], a.km, index)
    rows += [c for c in index["cells"] if c["key"] in set(a.cell) and c not in rows]
    readers = {}
    for level in {r["level"] for r in rows}:
        url = f"{base}/{level}.pmtiles"
        readers[level] = Reader(lru_cache(maxsize=4096)(lambda off, ln, url=url: get(url, off, ln)))
        readers[level].header()

    def one(r):
        f = out / f"{r['key']}.cell.xz"
        if f.exists():
            return 0
        d = readers[r["level"]].get(r["zoom"], r["x"], r["y"])
        if d is None or hashlib.sha256(d).hexdigest() != r["sha256"]:
            raise SystemExit(f"{r['key']}: missing or does not match its sha256")
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_bytes(d)
        return len(d)

    with ThreadPoolExecutor(8) as ex:
        got = list(ex.map(one, rows))
    print(f"{len(rows)} cells, {sum(got) / 1e6:.1f} MB fetched, every sha256 matches")


if __name__ == "__main__":
    main()
