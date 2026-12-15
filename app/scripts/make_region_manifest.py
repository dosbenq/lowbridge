#!/usr/bin/env python3
"""Build a region manifest (docs/interfaces/regions.md) from the existing build outputs, for local serving.

  app/scripts/make_region_manifest.py --version 2026.12.15            # writes data/lb055/serve/
  app/scripts/make_region_manifest.py --version 2026.12.16 --out ...  # a newer version: the app offers an update
  python3 app/scripts/serve_regions.py data/lb055/serve --rate 40    # http://127.0.0.1:8000/manifest.json

The output folder holds symlinks to the data files (no copies) and manifest.json with relative URLs.
Graph and search files also get a compressed copy, <name>.xz (LZMA2 in an .xz container, which the app's Compression
framework decodes), and the manifest entry gains encoding/compressed_url/compressed_size/compressed_sha256 (regions.md,
manifest minor 1). `size` and `sha256` stay those of the decompressed file. Tiles and terrain are already gzip-compressed
(xz saves 0 to 0.2%), so they are served as they are. --compress none turns it off. An existing .xz is reused only if it
decompresses to the current source (checked, not judged by file times); otherwise it is rewritten.
"""
import argparse, hashlib, json, lzma, os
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


def compress_xz(src: Path, dst: Path, preset: int, src_sha256=None) -> None:
    """Writes `src` as a single-stream .xz (CRC64, as `xz` does by default) next to the other served files.
    An existing `dst` is kept only if it decompresses to exactly `src` (never judged by file times: a different
    --source or a new build must not pick up another file's .xz); `--preset` applies to files that are (re)written."""
    want = src_sha256 or sha256(src)
    if dst.exists():
        try:
            if sha256_of_xz(dst) == want:
                return
        except (lzma.LZMAError, AssertionError, EOFError):
            pass
    tmp = dst.with_name(dst.name + ".tmp")
    c = lzma.LZMACompressor(format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC64, preset=preset)
    with open(src, "rb") as f, open(tmp, "wb") as o:
        while chunk := f.read(4 << 20):
            o.write(c.compress(chunk))
        o.write(c.flush())
    tmp.replace(dst)


def sha256_of_xz(path: Path) -> str:
    """sha256 of the decompressed content, streamed: proves the .xz decodes to the file it stands for."""
    h, d = hashlib.sha256(), lzma.LZMADecompressor(format=lzma.FORMAT_XZ)
    with open(path, "rb") as f:
        while chunk := f.read(4 << 20):
            h.update(d.decompress(chunk))
    assert d.eof, f"{path} is truncated"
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
    ap.add_argument("--compress", default="graph,search", metavar="ROLES",
                    help="roles to publish compressed as well (comma separated, or none); default graph,search")
    ap.add_argument("--preset", type=int, default=6, help="xz preset; 6 (8 MiB window) is within 1%% of 9 on graphs and keeps decoder memory small")
    ap.add_argument("--bbox", type=float, nargs=4, default=[-84.33, 33.84, -75.46, 36.59], metavar=("W", "S", "E", "N"))
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    compress = set() if a.compress == "none" else set(a.compress.split(","))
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
        if role in compress:
            xz = a.out / (name + ".xz")
            compress_xz(p, xz, a.preset, files[-1]["sha256"])
            if sha256_of_xz(xz) != files[-1]["sha256"]:
                raise SystemExit(f"{xz} does not decompress to {p}")
            files[-1].update({"encoding": "xz", "compressed_url": xz.name, "compressed_size": xz.stat().st_size, "compressed_sha256": sha256(xz)})
            print(f"{role}: {xz.name} {files[-1]['compressed_size']} bytes ({100 * files[-1]['compressed_size'] / files[-1]['size']:.1f}%)")
    manifest = {"format": "lowbridge-regions", "version": 1, "minor": 1, "regions": [
        {"id": a.id, "name": a.name, "bbox": a.bbox, "data_version": a.version, "files": files}]}
    (a.out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("wrote", (a.out / "manifest.json").relative_to(ROOT) if a.out.is_relative_to(ROOT) else a.out / "manifest.json")


if __name__ == "__main__":
    main()
