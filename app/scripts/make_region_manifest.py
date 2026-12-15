#!/usr/bin/env python3
"""Build a region manifest (docs/interfaces/regions.md) from the existing build outputs, for local serving.

  app/scripts/make_region_manifest.py --version 2026.12.15            # writes data/lb055/serve/
  app/scripts/make_region_manifest.py --version 2026.12.16 --out ...  # a newer version: the app offers an update
  python3 app/scripts/serve_regions.py data/lb055/serve --rate 40    # http://127.0.0.1:8000/manifest.json

The output folder holds symlinks to the data files (no copies) and manifest.json with relative URLs.
"""
import argparse, hashlib, json, os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# role -> (source under data/, file name in the region)
SOURCES = {
    "tiles": ("lb013/nc-z14.pmtiles", "nc.pmtiles"),
    "graph": ("m4/north-carolina.graph", "north-carolina.graph"),
    "search": ("m2/north-carolina.search.sqlite", "north-carolina.search.sqlite"),
    "terrain": ("lb021/terrain.pmtiles", "terrain.pmtiles"),  # optional
}


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(4 << 20):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", required=True, help="data version, dotted numbers, e.g. 2026.12.15")
    ap.add_argument("--out", type=Path, default=ROOT / "data/lb055/serve")
    ap.add_argument("--id", default="north-carolina")
    ap.add_argument("--name", default="North Carolina")
    ap.add_argument("--source", action="append", default=[], metavar="ROLE=PATH",
                    help="use PATH (under data/) for ROLE instead of the default, e.g. --source graph=m5/north-carolina.graph; "
                         "different bytes make a version bump a real update")
    ap.add_argument("--bbox", type=float, nargs=4, default=[-84.33, 33.84, -75.46, 36.59], metavar=("W", "S", "E", "N"))
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    files = []
    sources = dict(SOURCES)
    for o in a.source:
        role, _, path = o.partition("=")
        if role not in sources or not path:
            ap.error(f"--source expects ROLE=PATH with ROLE one of {', '.join(sources)}")
        sources[role] = (path, sources[role][1])
    for role, (src, name) in sources.items():
        p = ROOT / "data" / src
        if not p.exists():
            print(f"skip {role}: {src} not found")
            continue
        link = a.out / name
        if link.is_symlink() or link.exists():
            link.unlink()
        link.symlink_to(p.resolve())
        files.append({"role": role, "name": name, "url": name, "size": p.stat().st_size, "sha256": sha256(p)})
        print(f"{role}: {name} {files[-1]['size']} bytes")
    manifest = {"format": "lowbridge-regions", "version": 1, "regions": [
        {"id": a.id, "name": a.name, "bbox": a.bbox, "data_version": a.version, "files": files}]}
    (a.out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("wrote", (a.out / "manifest.json").relative_to(ROOT) if a.out.is_relative_to(ROOT) else a.out / "manifest.json")


if __name__ == "__main__":
    main()
