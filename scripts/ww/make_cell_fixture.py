"""Cut the committed Durham test graph into v1 cells at a fine zoom and write them uncompressed, as a fixture for the Swift tests (WW-7).

  python scripts/ww/make_cell_fixture.py [--out engine/swift/LowbridgeEngine/Tests/LowbridgeEngineTests/Cells]

The cells are stored as `<level>/<zoom>/<x>/<y>.cell` (not `.cell.xz`): the Swift reader falls back to that name and decodes it as it is, so
the tests need no xz decoder and run on Linux. `cells.json` lists them like the real index (sizes are of the files in this folder).
"""
import argparse
import hashlib
import json
import lzma
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import cells_v1 as cv  # noqa: E402

LEVELS = {"local": (13, None), "mid": (11, 3), "hw": (10, 2)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "engine/swift/LowbridgeEngine/Tests/LowbridgeEngineTests/Cells"))
    a = ap.parse_args()
    out = Path(a.out)
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    with tempfile.TemporaryDirectory() as td:
        index, _ = cv.build(cv.Whole(ROOT / "tests/regression/durham.graph"), td, LEVELS)
        for r in index["cells"]:
            raw = lzma.decompress((Path(td) / (r["key"] + ".cell.xz")).read_bytes())
            p = out / (r["key"] + ".cell")
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(raw)
            r["size"], r["sha256"] = len(raw), hashlib.sha256(raw).hexdigest()
            for k in ("shape_size", "shape_sha256", "shape_raw", "shape_raw_sha256"):
                r.pop(k, None)
        (out / "cells.json").write_text(json.dumps(index, separators=(",", ":")))
    print(f"{len(index['cells'])} cells, {sum(r['size'] for r in index['cells']) / 1e6:.2f} MB in {out}")


if __name__ == "__main__":
    main()
