"""Checks a packed US search set before it is published: every shard is read back through the PMTiles index and must match both hashes in
manifest.json, open as a sound search 1.4 file, and share no id with another shard.

  uv run --with pmtiles python scripts/ww/verify_search_pack.py PACK
"""
import hashlib
import json
import lzma
import sqlite3
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path


def check(job):
    from pmtiles.reader import MmapSource, Reader
    pack, rows = job
    out = []
    with open(Path(pack) / "search.pmtiles", "rb") as f:
        get = Reader(MmapSource(f)).get
        for c in rows:
            name, d = f"{c['z']}/{c['x']}/{c['y']}", get(c["z"], c["x"], c["y"])
            if d is None or len(d) != c["size"] or hashlib.sha256(d).hexdigest() != c["sha256"]:
                out.append((name, "stored bytes differ", None))
                continue
            raw = lzma.decompress(d)
            if len(raw) != c["raw"] or hashlib.sha256(raw).hexdigest() != c["raw_sha256"]:
                out.append((name, "unpacked bytes differ", None))
                continue
            db = sqlite3.connect(":memory:")
            db.deserialize(raw)
            meta = dict(db.execute("SELECT key, value FROM meta"))
            ok = db.execute("PRAGMA quick_check").fetchone()[0] == "ok" and meta["format"] == "lowbridge-search" and meta["version_minor"] == "4"
            ids = [db.execute(f"SELECT min(id), max(id), count(*) FROM {t}").fetchone() for t in ("place", "addr_street")]
            ok = ok and ids[0][2] == c["places"] and int(meta["address_points"]) == c["address_points"]
            out.append((name, None if ok else "bad file", ids))
            db.close()
    return out


def main(pack):
    m = json.loads((Path(pack) / "manifest.json").read_text())
    for f in m["files"]:
        h = hashlib.sha256()
        with open(Path(pack) / f["name"], "rb") as s:
            for chunk in iter(lambda: s.read(1 << 22), b""):
                h.update(chunk)
        assert h.hexdigest() == f["sha256"], f["name"]
    with ProcessPoolExecutor(3) as ex:
        done = [r for part in ex.map(check, [(pack, m["shards"][i::60]) for i in range(60)]) for r in part]
    bad = [(n, e) for n, e, _ in done if e]
    for table in (0, 1):
        spans = sorted((i[table][0], i[table][1]) for _, e, i in done if not e and i[table][2])
        bad += [("ids", "overlap")] * sum(a[1] >= b[0] for a, b in zip(spans, spans[1:]))
    tiles = {(c["z"], c["x"], c["y"]) for c in m["shards"]}
    bad += [(f"{z}/{x}/{y}", "inside another shard") for z, x, y in tiles if any((z - k, x >> k, y >> k) in tiles for k in range(1, z - 7))]
    print(len(done), "shards,", sum(c["raw"] for c in m["shards"]) / 1e9, "GB unpacked,", len(bad), "problems", bad[:5])
    sys.exit(bool(bad))


if __name__ == "__main__":
    main(sys.argv[1])
