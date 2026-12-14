"""LB-003 step 2: 1,000 random origin/destination node pairs, fixed seed.

Usage: uv run python -I make_pairs.py <graph.bin> <out_dir> [count=1000] [seed=20261214]

Uniform over node ids of the (strongly connected) graph, s != t.
Writes pairs.bin (uint32 count, then count x (uint32 s, uint32 t), little-endian)
and pairs.csv (idx,s,t,s_lat,s_lon,t_lat,t_lon).
"""
import os
import sys

import numpy as np


def main(gpath, out_dir, count=1000, seed=20261214):
    hdr = np.fromfile(gpath, "<u4", count=4)
    n, m = int(hdr[2]), int(hdr[3])
    coords_off = 16 + 4 * (2 * (n + 1) + 4 * m)
    lat = np.fromfile(gpath, "<f4", count=n, offset=coords_off)
    lon = np.fromfile(gpath, "<f4", count=n, offset=coords_off + 4 * n)
    rng = np.random.default_rng(seed)
    s = rng.integers(0, n, count)
    t = rng.integers(0, n, count)
    while (bad := s == t).any():
        t[bad] = rng.integers(0, n, int(bad.sum()))
    with open(os.path.join(out_dir, "pairs.bin"), "wb") as f:
        f.write(np.array([count], "<u4").tobytes())
        f.write(np.column_stack([s, t]).astype("<u4").tobytes())
    with open(os.path.join(out_dir, "pairs.csv"), "w") as f:
        f.write("idx,s,t,s_lat,s_lon,t_lat,t_lon\n")
        for i in range(count):
            f.write(f"{i},{s[i]},{t[i]},{lat[s[i]]:.6f},{lon[s[i]]:.6f},{lat[t[i]]:.6f},{lon[t[i]]:.6f}\n")
    print(f"wrote {count} pairs (seed {seed}) for n={n}")


if __name__ == "__main__":
    a = sys.argv
    main(a[1], a[2], int(a[3]) if len(a) > 3 else 1000, int(a[4]) if len(a) > 4 else 20261214)
