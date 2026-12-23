"""The packed house numbers of a v1.4 search index (`addr_street.points`, docs/interfaces/search.md), for clipping and cutting."""


def unpack(lat0, lon0, blob):
    """-> [(house number, lat_e5, lon_e5)], ascending by number."""
    out, vals, x, s, n = [], [], 0, 0, 0
    for b in blob:
        x |= (b & 0x7F) << s
        if b & 0x80:
            s += 7
            continue
        vals.append(x)
        x, s = 0, 0
        if len(vals) == 3:
            n += vals[0]
            out.append((n, lat0 + vals[1], lon0 + vals[2]))
            vals = []
    return out


def pack(points):
    """[(house number, lat_e5, lon_e5)], ascending by number -> (south-most lat_e5, west-most lon_e5, blob), as scripts/searchq/add_overture.py."""
    lat0, lon0 = min(p[1] for p in points), min(p[2] for p in points)
    out, prev = bytearray(), 0
    for n, la, lo in points:
        for v in (n - prev, la - lat0, lo - lon0):
            while v >= 0x80:
                out.append((v & 0x7F) | 0x80)
                v >>= 7
            out.append(v)
        prev = n
    return lat0, lon0, bytes(out)
