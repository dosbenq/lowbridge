"""NAV-3: what the US road network looks like to the cost model: length, speed-limit time and signals by road class and junction density,
from a stratified random sample of the local graph cells. Input of typical_speeds.py. No outside data.

  uv run python scripts/nav3/network_stats.py [--cells-per-stratum 160] --out data/nav3/network.json
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/ww"))
import cells_v1  # noqa: E402

BINS = [0, 5, 10, 15, 20, 25, 35, 50, 80, 1e9]  # junctions per km2


def cell_stats(c):
    a, n = c.a, len(c.osm)
    src = np.repeat(np.arange(n), np.diff(c.first.astype(np.int64)))
    tgt = np.where(c.tgt == cells_v1.NONE, n + np.arange(len(src)), c.tgt.astype(np.int64))  # a border target is a neighbour of its own
    pairs = np.unique(np.concatenate([np.column_stack([src, tgt]), np.column_stack([tgt, src])]), axis=0)
    legs = np.bincount(pairs[:, 0], minlength=n)[:n]
    ll = c.latlon / 1e7
    key = np.floor(ll[:, 0] / 0.01).astype(np.int64) << 32 | (np.floor(ll[:, 1] / 0.01).astype(np.int64) & 0xFFFFFFFF)
    cells, inv = np.unique(key, return_inverse=True)
    dens = (np.bincount(inv, weights=legs >= 3) [inv] / (1.1132 * np.cos(np.radians(ll[:, 0])) * 1.1057))[src]
    sig = np.zeros(len(src))
    f = a["feat"].tobytes()
    f = np.frombuffer(f, dtype=[("e", "<u4"), ("s", "<u4"), ("fr", "<u2"), ("t", "u1"), ("d", "u1")])
    np.add.at(sig, f["e"][f["t"] == 3], 1)
    link = (a["e_flags"] & 2) != 0
    ok = (a["e_flags"] & 16) == 0
    cls = np.where(c.rc < 9, c.rc, 9)
    out = np.zeros((10, 2, len(BINS) - 1, 4))  # length km, limit hours, signals, speed-tagged km
    b = np.digitize(dens, BINS) - 1
    for k, v in enumerate((a["e_len"] / 1e4, c.w / 3.6e6, sig, a["e_len"] / 1e4 * ((a["e_flags"] & 128) != 0))):
        np.add.at(out[..., k], (cls[ok], link[ok].astype(int), b[ok]), v[ok])
    return out


URBAN = 15  # junctions per km2: marks 45% of motorway length as urban, close to the urban share of US freeway mileage


def summarize(tot, urban=URBAN, path=ROOT / "ml/typical/network.json"):
    """The means typical_speeds.py needs, by area and class (ramps left out)."""
    k, names = BINS.index(urban), "motorway trunk primary secondary tertiary unclassified residential".split()
    out = {"urban_junctions_per_km2": urban, "source": "us-20261215-v1 local cells, stratified sample; scripts/nav3/network_stats.py", "rural": {}, "urban": {}}
    for area, sl in (("rural", slice(0, k)), ("urban", slice(k, None))):
        for i, n in enumerate(names):
            km, h, sig, tag = tot[i, 0, sl].sum(0)
            out[area][n] = {"directed_km": round(km), "limit_s_per_km": round(h * 3600 / km, 2), "signals_per_km": round(sig / km, 3), "speed_tagged": round(tag / km, 2)}
    Path(path).write_text(json.dumps(out, indent=1) + "\n")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--cells-per-stratum", type=int, default=160)
    ap.add_argument("--out", required=True)
    o = ap.parse_args()
    s = cells_v1.CellStore(ROOT / "data/ww20/cells")
    rows = sorted((c for c in s.index["cells"] if c["level"] == "local"), key=lambda c: (c["edges"], c["key"]))
    rng, tot = np.random.default_rng(3), 0
    cum = np.cumsum([c["edges"] for c in rows])
    for lo, hi in ((0, .5), (.5, .8), (.8, 1)):  # strata by share of the national edge count
        grp = [c for c, x in zip(rows, cum) if lo * cum[-1] < x <= hi * cum[-1]]
        pick = rng.choice(len(grp), min(o.cells_per_stratum, len(grp)), replace=False)
        part = 0
        for i in pick:
            part = part + cell_stats(s.get("local", grp[i]["x"], grp[i]["y"]))
            s.cache.clear()
        tot = tot + part * len(grp) / len(pick)
        print(len(grp), "cells,", len(pick), "read", flush=True)
    Path(o.out).write_text(json.dumps({"bins": BINS[:-1], "table": tot.tolist()}))
    summarize(tot)
    names = "motorway trunk primary secondary tertiary unclassified residential living service other".split()
    for i, nm in enumerate(names[:7]):
        for l in (0, 1):
            t = tot[i, l]
            print(f"{nm + ('_link' if l else ''):16}", "km1000", *(f"{x / 1000:6.1f}" for x in t[:, 0]), "| mph", *(f"{x:3.0f}" for x in t[:, 0] / np.maximum(t[:, 1], 1e-9) / 1.609),
                  "| sig/km", *(f"{x:.2f}" for x in t[:, 2] / np.maximum(t[:, 0], 1e-9)), "| tagged", *(f"{x:.2f}" for x in t[:, 3] / np.maximum(t[:, 0], 1e-9)))
