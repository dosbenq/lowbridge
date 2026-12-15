#!/usr/bin/env python3
"""Size estimates for delta updates of region files (#135), standard library only.

  app/scripts/delta_estimate.py graph  data/m4/north-carolina.graph data/m5/north-carolina.graph
  app/scripts/delta_estimate.py sqlite data/m7/north-carolina.search.sqlite data/m8/north-carolina.search.sqlite
  app/scripts/delta_estimate.py file   OLD NEW          # generic: blocks and the lzma proxy only

For an OLD -> NEW pair it prints what a client that already has OLD would have to fetch under each scheme:
  whole file      NEW as is (what an update costs today when the sha256 changed)
  block dedup     NEW's 4 KB blocks whose content is not anywhere in OLD (what an rsync/casync style diff sends, before compression)
  positional      pages (4 KB, or the SQLite page size) that differ at the same offset
  per section     graph only: sections whose CRC-32 in the section table changed (the table has it, no hashing needed)
  lzma proxy      compressed(OLD + NEW) - compressed(OLD): what a patch that can copy from OLD would cost with an LZ77 window the
                  size of the file (a stand-in for bsdiff / zstd --patch-from / xdelta3, none of which is installed here)
Compressed numbers use lzma preset 1 with a 512 MB dictionary; "changed bytes, lzma" compresses only the bytes the scheme sends.
"""
import hashlib, lzma, struct, sys, time
from pathlib import Path

BLOCK = 4096
SECTIONS = {1: "NODES", 2: "NODE_FLAGS", 3: "FWD_FIRST_OUT", 4: "EDGES", 5: "REV_FIRST_IN", 6: "REV_EDGES", 7: "EDGE_ATTRS", 8: "LABELS",
            9: "LANES", 10: "GEOMETRY", 11: "CONDITIONALS", 12: "WEEK_MASKS", 13: "TURN_RESTRICTIONS", 14: "RESTRICTION_EDGES",
            15: "STRINGS", 16: "EDGE_WAY_IDS", 17: "NODE_OSM_IDS", 18: "METADATA", 19: "LABEL_SIGNS", 20: "FEATURES",
            22: "CURVATURE", 23: "GRADIENT", 24: "GRADIENT_INDEX"}


def mb(n): return f"{n / 1e6:9.1f} MB"


def xz_filters(): return [{"id": lzma.FILTER_LZMA2, "preset": 1, "dict_size": 1 << 29}]


def xz_size(chunks):
    c = lzma.LZMACompressor(format=lzma.FORMAT_RAW, filters=xz_filters())
    n = sum(len(c.compress(b)) for b in chunks)
    return n + len(c.flush())


def read_chunks(path, size=1 << 22):
    with open(path, "rb") as f:
        while b := f.read(size):
            yield b


def block_hashes(path, block):
    out = []
    with open(path, "rb") as f:
        while b := f.read(block):
            out.append(hashlib.blake2b(b, digest_size=16).digest())
    return out


def block_scheme(old, new, block):
    """(bytes of new blocks absent from old, bytes of blocks differing at the same offset)"""
    ho, hn = block_hashes(old, block), block_hashes(new, block)
    so = set(ho)
    size = new.stat().st_size
    last = size - (len(hn) - 1) * block  # the final block may be short
    def nbytes(i): return last if i == len(hn) - 1 else block
    dedup = sum(nbytes(i) for i, h in enumerate(hn) if h not in so)
    posn = sum(nbytes(i) for i, h in enumerate(hn) if i >= len(ho) or ho[i] != h)
    return dedup, posn, hn


def lzma_proxy(old, new):
    c = lzma.LZMACompressor(format=lzma.FORMAT_RAW, filters=xz_filters())
    n_old = sum(len(c.compress(b)) for b in read_chunks(old))
    n_all = n_old + sum(len(c.compress(b)) for b in read_chunks(new))
    n_all += len(c.flush())
    return n_all - n_old, n_old, xz_size(read_chunks(new))


def sections(path):
    with open(path, "rb") as f:
        h = f.read(32)
        assert h[:4] == b"LBGR", "not a graph file"
        count = struct.unpack_from("<I", h, 8)[0]
        t = f.read(32 * count)
    out = {}
    for i in range(count):
        sid, rec, off, ln, crc, _ = struct.unpack_from("<IIQQII", t, 32 * i)
        out[sid] = (off, ln, crc)
    return out


def graph_sections(old, new):
    so, sn = sections(old), sections(new)
    rows, send, send_xz = [], 0, 0
    with open(new, "rb") as fn:
        for sid, (off, ln, crc) in sorted(sn.items()):
            name = SECTIONS.get(sid, str(sid))
            same = sid in so and so[sid][2] == crc and so[sid][1] == ln
            if not same:
                send += ln
                fn.seek(off)
                data = fn.read(ln)
                xz = len(lzma.compress(data, format=lzma.FORMAT_RAW, filters=xz_filters())) if ln else 0
                send_xz += xz
            else:
                xz = 0
            rows.append((name, ln, "same" if same else ("new" if sid not in so else "changed"), xz))
    return rows, send, send_xz


def sqlite_page_size(path):
    with open(path, "rb") as f:
        ps = struct.unpack(">H", f.read(18)[16:18])[0]
    return 65536 if ps == 1 else ps


def main():
    kind, old, new = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
    t0 = time.time()
    print(f"{kind}: {old.name} ({mb(old.stat().st_size)}) -> {new.name} ({mb(new.stat().st_size)})")
    print(f"whole file                       {mb(new.stat().st_size)}   100.0%")
    block = sqlite_page_size(new) if kind == "sqlite" else BLOCK
    dedup, posn, _ = block_scheme(old, new, block)
    n = new.stat().st_size
    print(f"block dedup ({block // 1024} KB blocks)         {mb(dedup)}   {100 * dedup / n:5.1f}%")
    print(f"positional ({block // 1024} KB blocks)          {mb(posn)}   {100 * posn / n:5.1f}%")
    if kind == "graph":
        rows, send, send_xz = graph_sections(old, new)
        for name, ln, state, xz in rows:
            if ln:
                print(f"  section {name:18s} {mb(ln)}  {state:8s}" + (f" lzma {mb(xz)}" if state != "same" else ""))
        print(f"per section (changed or new)     {mb(send)}   {100 * send / n:5.1f}%   lzma of those {mb(send_xz)}")
    d, n_old, n_new = lzma_proxy(old, new)
    print(f"lzma proxy, compressed(old+new)-compressed(old)  {mb(d)}   {100 * d / n:5.1f}%   (compressed(old) alone {mb(n_old)}, compressed(new) alone {mb(n_new)} = {100 * n_new / n:.1f}%)")
    print(f"[{time.time() - t0:.0f} s]")


if __name__ == "__main__":
    main()
