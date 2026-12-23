#!/usr/bin/env python3
"""NAV-12: US state outlines for the toll estimate's state lookup.

Input: the US Census Bureau cartographic boundary file cb_2022_us_state_20m (shapefile, public domain as a US government work,
https://www.census.gov/geographies/mapping-files/time-series/geo/cartographic-boundary.html), unzipped.
Output: a compact JSON {"schema":..., "states": {"NC": [[ [lon,lat], ... ], ...rings]}}, coordinates rounded to 3 decimals.
Usage: build_us_states.py <dir with cb_2022_us_state_20m.shp/.dbf> <out.json>
"""
import json, struct, sys, pathlib

d = pathlib.Path(sys.argv[1]); base = d / "cb_2022_us_state_20m"
dbf = (base.with_suffix(".dbf")).read_bytes()
n, hl, rl = struct.unpack("<xxxxIHH", dbf[:12])
fields, off = [], 32
while dbf[off] != 0x0D:
    fields.append((dbf[off:off + 11].split(b"\0")[0].decode(), dbf[off + 16])); off += 32
recs = []
for i in range(n):
    r = dbf[hl + i * rl + 1: hl + (i + 1) * rl]; p = 0; row = {}
    for name, ln in fields:
        row[name] = r[p:p + ln].decode("latin1").strip(); p += ln
    recs.append(row)
shp = base.with_suffix(".shp").read_bytes(); pos = 100; out = {}; i = 0
while pos < len(shp):
    ln = struct.unpack(">xxxxI", shp[pos:pos + 8])[0] * 2; body = shp[pos + 8: pos + 8 + ln]; pos += 8 + ln
    t = struct.unpack("<i", body[:4])[0]
    if t != 5: i += 1; continue
    np_, npt = struct.unpack("<ii", body[36:44])
    parts = list(struct.unpack(f"<{np_}i", body[44:44 + 4 * np_])) + [npt]
    pts = struct.unpack(f"<{2 * npt}d", body[44 + 4 * np_: 44 + 4 * np_ + 16 * npt])
    rings = []
    for a, b in zip(parts, parts[1:]):
        ring, last = [], None
        for k in range(a, b):
            q = [round(pts[2 * k], 3), round(pts[2 * k + 1], 3)]
            if q != last: ring.append(q)
            last = q
        if len(ring) >= 4: rings.append(ring)
    st = recs[i]["STUSPS"]
    if st not in ("PR", "VI", "GU", "AS", "MP"): out[st] = rings
    i += 1
json.dump({"schema": "lowbridge.usstates.v1", "source": "US Census Bureau cb_2022_us_state_20m", "states": out}, open(sys.argv[2], "w"), separators=(",", ":"))
print(len(out), "states", sum(len(r) for v in out.values() for r in v), "points")
