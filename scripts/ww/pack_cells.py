"""Pack a v1 cell tree (scripts/ww/cells_v1.py build) for hosting: one PMTiles file per level, plus cells.json.

  uv run --with pmtiles python scripts/ww/pack_cells.py data/ww6 data/ww7b/pack

A tile of `<level>.pmtiles` is the stored bytes of that level's `.cell.xz` at the same z/x/y, so the app reads cells with the reader it
already uses for the basemap (range requests, directories cached). cells.json is copied unchanged: it carries each cell's size and sha256,
which the app checks before it caches a cell. Shape files (curvature, gradient) are not packed; routing does not read them.
"""
import json
import shutil
import sys
from pathlib import Path

from pmtiles.tile import Compression, TileType, zxy_to_tileid
from pmtiles.writer import Writer


def pack(src, out):
    src, out = Path(src), Path(out)
    out.mkdir(parents=True, exist_ok=True)
    index = json.loads((src / "cells.json").read_text())
    report = {}
    for level, info in index["levels"].items():
        rows = sorted((c for c in index["cells"] if c["level"] == level), key=lambda c: zxy_to_tileid(c["zoom"], c["x"], c["y"]))
        if not rows:
            continue
        dest = out / f"{level}.pmtiles"
        with open(dest, "wb") as f:
            w = Writer(f)
            for c in rows:
                data = (src / f"{c['key']}.cell.xz").read_bytes()
                if len(data) != c["size"]:
                    raise SystemExit(f"{c['key']}: {len(data)} bytes on disk, cells.json says {c['size']}; rebuild first")
                w.write_tile(zxy_to_tileid(c["zoom"], c["x"], c["y"]), data)
            z = info["zoom"]
            w.finalize({"tile_type": TileType.UNKNOWN, "tile_compression": Compression.NONE, "min_zoom": z, "max_zoom": z,
                        "min_lon_e7": -1800000000, "min_lat_e7": -850000000, "max_lon_e7": 1800000000, "max_lat_e7": 850000000,
                        "center_zoom": z, "center_lon_e7": 0, "center_lat_e7": 0},
                       {"format": "lowbridge-cells", "format_major": index["format_major"], "level": level})
        report[level] = (len(rows), dest.stat().st_size)
    shutil.copyfile(src / "cells.json", out / "cells.json")
    return report


if __name__ == "__main__":
    for level, (n, size) in pack(sys.argv[1], sys.argv[2]).items():
        print(f"{level}.pmtiles: {n} cells, {size / 1e6:.1f} MB")
