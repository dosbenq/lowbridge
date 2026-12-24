"""Cut the walk UI test's tiles out of real ones: downtown Durham only, a few tens of KB, committed in UITests/WalkTiles.

    uv run python app/Lowbridge/UITests/make_walk_tiles.py <tiles-dir with .walk.xz> app/Lowbridge/UITests/WalkTiles

Contains data (c) OpenStreetMap contributors (ODbL). Format: docs/interfaces/walk.md.
"""
import importlib.util
import lzma
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("walk_tiles", ROOT / "scripts" / "walk" / "walk_tiles.py")
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)

SOUTH, NORTH, WEST, EAST = 35_988_000, 35_998_000, -78_909_000, -78_898_000  # degrees x 1e6


def decode(data):
    """A tile's bytes -> the (way id, kind, bits, name, ids, lats, lons, node flags) pieces encode_tile takes."""
    at = 5

    def number():
        nonlocal at
        v = shift = 0
        while True:
            c = data[at]
            at += 1
            v |= (c & 127) << shift
            if c < 128:
                return v
            shift += 7

    def run(n):
        out, total = [], 0
        for _ in range(n):
            z = number()
            total += (z >> 1) ^ -(z & 1)
            out.append(total)
        return out

    lengths = [number() for _ in range(number())]
    strings = []
    for n in lengths:
        strings.append(data[at:at + n].decode())
        at += n
    count = number()
    ids, lats, lons = run(count), run(count), run(count)
    flags = data[at:at + count]
    at += count
    ways = number()
    way_ids = run(ways)
    kinds = data[at:at + ways]
    at += ways
    bits, names, sizes = ([number() for _ in range(ways)] for _ in range(3))
    refs, start = run(sum(sizes)), 0
    for i in range(ways):
        r = refs[start:start + sizes[i]]
        start += sizes[i]
        yield way_ids[i], kinds[i], bits[i], strings[names[i]], [ids[j] for j in r], [lats[j] for j in r], [lons[j] for j in r], [flags[j] for j in r]


def crop(piece):
    """The runs of a piece that lie inside the box."""
    way, kind, bits, name, ids, lats, lons, flags = piece
    inside = [SOUTH <= a <= NORTH and WEST <= o <= EAST for a, o in zip(lats, lons)]
    start = None
    for i in range(len(ids) + 1):
        if i < len(ids) and inside[i]:
            start = i if start is None else start
            continue
        if start is not None and i - start >= 2:
            yield way, kind, bits, name, ids[start:i], lats[start:i], lons[start:i], flags[start:i]
        start = None


def main():
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    total = 0
    for f in sorted(src.glob("*/*.walk.xz")):
        x, y = int(f.parent.name), int(f.name.split(".")[0])
        if (x, y) != W.tile_xy((SOUTH + NORTH) / 2e6, (WEST + EAST) / 2e6, W.ZOOM):
            continue
        pieces = [p for piece in decode(lzma.decompress(f.read_bytes())) for p in crop(piece)]
        data = W.encode_tile(pieces)
        dest = out / str(x) / f"{y}.walk"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        total += len(data)
        print(dest, len(pieces), "ways", len(data), "bytes")
    if not total:
        raise SystemExit("no tile of downtown Durham in " + str(src))


if __name__ == "__main__":
    main()
