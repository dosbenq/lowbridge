#!/usr/bin/env python3
"""The highway skeleton of a cell set (docs/interfaces/graph_cells.md, "Long trips"), as the app bundles it.

  python3 -I scripts/ww/highway_skeleton.py <cells dir> <out.lbsk.xz>

Builds the engine's `lowbridge-cells` tool if needed (LB_CELLS_TOOL names one that is built), runs its `skeleton` command and compresses the result.
"""
import lzma
import os
import subprocess
import sys
from pathlib import Path

PACKAGE = Path(__file__).resolve().parents[2] / "engine" / "swift" / "LowbridgeEngine"

if __name__ == "__main__":
    cells, out = Path(sys.argv[1]), Path(sys.argv[2])
    tool = os.environ.get("LB_CELLS_TOOL")
    if not tool:
        subprocess.run(["swift", "build", "-c", "release", "--package-path", str(PACKAGE), "--product", "lowbridge-cells"], check=True)
        tool = str(PACKAGE / ".build" / "release" / "lowbridge-cells")
    raw = out.with_suffix(".tmp")
    try:
        subprocess.run([tool, "skeleton", str(cells), str(raw)], check=True)
        out.write_bytes(lzma.compress(raw.read_bytes(), preset=9 | lzma.PRESET_EXTREME))
    finally:
        raw.unlink(missing_ok=True)
    print(f"{out.name}: {out.stat().st_size} bytes")
