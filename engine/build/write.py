"""Serialise to the binary format in docs/interfaces/graph.md (v1.4)."""
import json
import struct
import zlib

import numpy as np

from . import tags as T
from .graph import NONE

EDGE_DT = np.dtype([("target", "<u4"), ("weight", "<u4"), ("length_dm", "<u4"), ("geom_first", "<u4"),
                    ("attr", "<u4"), ("label", "<u4"), ("geom_count", "<u2"), ("flags", "<u2"),
                    ("road_class", "u1"), ("speed", "u1"), ("reserved", "<u2")])
assert EDGE_DT.itemsize == 32


def _arr(x, dt):
    return np.ascontiguousarray(x).astype(dt).tobytes()


def write(path, raw, g, restrictions, meta):
    pool = raw.pool
    # LANES, CONDITIONALS, WEEK_MASKS, EDGE_ATTRS
    lanes, lane_idx, conds, masks, mask_idx, rec = bytearray(), {(): NONE}, bytearray(), bytearray(), {}, bytearray()

    def cond_rec(r):
        key, vc, bad, val, thr, mask, rawtxt = r
        if mask is None:
            mi = NONE
        else:
            if mask not in mask_idx:
                mask_idx[mask] = len(mask_idx)
                masks.extend(mask.to_bytes(84, "little"))
            mi = mask_idx[mask]
        mph = key == 7 and T.speed_is_mph(rawtxt.partition("@")[0], raw.bare_mph)  # maxspeed unit (1.2)
        conds.extend(struct.pack("<BBBBIIIIB3x", key, vc, bad, 0, val, thr, mi, pool.add(rawtxt), mph))
        return len(conds) // 24 - 1

    for a in raw.attrs.items:
        h, wd, ln, wt, wh, ax, acc, nl, tl, cs, bw = a
        if tl not in lane_idx:
            lane_idx[tl] = len(lanes) // 2
            lanes.extend(struct.pack(f"<{len(tl)}H", *tl))
        cf = cond_rec(cs[0]) if cs else NONE
        for r in cs[1:]:
            cond_rec(r)
        rec.extend(struct.pack("<6HHBBIIHB5x", h, wd, ln, wt, wh, ax, acc, nl, min(len(tl), 255), lane_idx[tl],
                               cf, len(cs), bw))
    # turn restrictions
    tr, re_ = bytearray(), bytearray()
    for seq, ap, exc, rule in restrictions:
        tr.extend(struct.pack("<IBBHI", len(re_) // 4, len(seq), ap, exc, cond_rec(rule) if rule else NONE))
        re_.extend(struct.pack(f"<{len(seq)}I", *seq))
    labels = b"".join(struct.pack("<4I", *x[:4]) for x in raw.labels.items)
    signs = b"".join(struct.pack("<2I", *x[4:]) for x in raw.labels.items)

    E = np.zeros(g.m, EDGE_DT)
    for name, v in (("target", g.e_tgt), ("weight", g.weight), ("length_dm", g.length_dm),
                    ("geom_first", g.geom_first), ("attr", g.attr), ("label", g.label), ("geom_count", g.geom_count),
                    ("flags", g.flags), ("road_class", g.road_class), ("speed", g.speed)):
        E[name] = v
    rev = np.zeros((g.m, 2), "<u4")
    rev[:, 0], rev[:, 1] = g.rev_src, g.rev_edge

    bb = g.node_xy
    meta = dict(meta, elevation=dict(g.elev, source="AWS Terrain Tiles (terrarium) z12") if g.elev and g.grad is not None
                else dict(available=False), format="lowbridge-graph", version="1.4",
                bbox=[round(float(v) * 1e-7, 7) for v in (bb[:, 1].min(), bb[:, 0].min(), bb[:, 1].max(), bb[:, 0].max())],
                counts=dict(raw.cnt, nodes=g.n, edges=g.m, turn_restrictions=len(restrictions)))
    sections = [  # (id, record_size, bytes)
        (1, 8, _arr(g.node_xy, "<i4")), (2, 2, _arr(g.node_flags, "<u2")),
        (3, 4, _arr(g.fwd_first, "<u4")), (4, 32, E.tobytes()),
        (5, 4, _arr(g.rev_first, "<u4")), (6, 8, rev.tobytes()),
        (7, 32, bytes(rec)), (8, 16, labels), (9, 2, bytes(lanes)), (10, 8, _arr(g.geom, "<i4")),
        (11, 24, bytes(conds)), (12, 84, bytes(masks)), (13, 12, bytes(tr)), (14, 4, bytes(re_)),
        (15, 0, bytes(pool.blob)), (16, 8, _arr(g.way_id, "<u8")), (17, 8, _arr(g.node_ref, "<u8")),
        (18, 0, json.dumps(meta, indent=1).encode()), (19, 8, signs),
        (20, 12, g.features.tobytes()), (22, 1, g.curv.tobytes())]
    if g.grad is not None:
        sections += [(23, 1, g.grad.tobytes()), (24, 4, _arr(g.grad_index, "<u4"))]
    out = bytearray(32 + 32 * len(sections))
    for i, (sid, rs, b) in enumerate(sections):
        assert rs == 0 or len(b) % rs == 0
        out.extend(b"\0" * (-len(out) % 16))
        struct.pack_into("<IIQQII", out, 32 + 32 * i, sid, rs, len(out), len(b), zlib.crc32(b), 0)
        out.extend(b)
    out[:32] = struct.pack("<4sHHIIIIQ", b"LBGR", 1, 4, len(sections), g.n, g.m, 1, len(out))
    with open(path, "wb") as f:
        f.write(out)
    return len(out)
