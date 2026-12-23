"""The manifests of the published search set and address layers, cut to what a phone needs and shipped in the app, so a first search does not fetch
them: 0.75 MB less, and one round trip less for each file, because the byte offset of every shard is in them too.

  uv run --with pmtiles python scripts/ww/bundle_manifests.py SEARCH_PACK SEARCH_VERSION ADDRESS_PACK ADDRESS_VERSION

Run it when the app moves to another published version. The app reads the full manifest from the server for any other version.
"""
import json
import sys
from pathlib import Path

from pmtiles.reader import MmapSource
from pmtiles.tile import deserialize_directory, deserialize_header, tileid_to_zxy

DEST = Path(__file__).resolve().parents[2] / "app/Search/Sources/LowbridgeSearch/manifests"
KEEP = ("z", "x", "y", "size", "raw", "sha256", "raw_sha256")


def offsets(path):
    """{(z, x, y): (offset in the file, length)}"""
    out = {}
    with open(path, "rb") as f:
        get = MmapSource(f)
        h = deserialize_header(get(0, 127))

        def walk(off, length):
            for e in deserialize_directory(get(off, length)):
                if e.run_length == 0:
                    walk(h["leaf_directory_offset"] + e.offset, e.length)
                else:
                    assert e.run_length == 1
                    out[tileid_to_zxy(e.tile_id)] = (h["tile_data_offset"] + e.offset, e.length)
        walk(h["root_offset"], h["root_length"])
    return out


def rows(shards, path):
    at = offsets(path)
    out = []
    for c in shards:
        off, length = at[c["z"], c["x"], c["y"]]
        assert length == c["size"]
        out.append({k: c[k] for k in KEEP} | {"offset": off})
    return out


def main(pack, version, apack, aversion):
    pack, apack = Path(pack), Path(apack)
    DEST.mkdir(exist_ok=True)
    for old in DEST.glob("*.json"):
        old.unlink()
    m = json.loads((pack / "manifest.json").read_text())
    out = {"format": m["format"], "format_major": m["format_major"], "shards": rows(m["shards"], pack / "search.pmtiles")}
    (DEST / f"search-{version}.json").write_text(json.dumps(out, separators=(",", ":")))
    a = json.loads((apack / "manifest.json").read_text())
    for s in a["sources"]:
        s["shards"] = rows(s["shards"], apack / s["file"])
    (DEST / f"addresses-{aversion}.json").write_text(json.dumps({k: a[k] for k in ("format", "format_major", "sources")}, separators=(",", ":"), ensure_ascii=False))
    for p in sorted(DEST.glob("*.json")):
        print(p.name, p.stat().st_size)


if __name__ == "__main__":
    main(*sys.argv[1:5])
