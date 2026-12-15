"""Independent reader for .graph files, written from docs/interfaces/graph.md (struct, no shared code)."""
import json
import struct
import zlib

NONE = 0xFFFFFFFF
NAMES = {1: "NODES", 2: "NODE_FLAGS", 3: "FWD_FIRST_OUT", 4: "EDGES", 5: "REV_FIRST_IN", 6: "REV_EDGES",
         7: "EDGE_ATTRS", 8: "LABELS", 9: "LANES", 10: "GEOMETRY", 11: "CONDITIONALS", 12: "WEEK_MASKS",
         13: "TURN_RESTRICTIONS", 14: "RESTRICTION_EDGES", 15: "STRINGS", 16: "EDGE_WAY_IDS",
         17: "NODE_OSM_IDS", 18: "METADATA", 19: "LABEL_SIGNS", 20: "FEATURES",
         22: "CURVATURE", 23: "GRADIENT", 24: "GRADIENT_INDEX"}


class Graph:
    def __init__(self, path):
        d = open(path, "rb").read()
        self.magic, self.major, self.minor, cnt, self.n, self.m, self.flags, self.size = struct.unpack_from("<4sHHIIIIQ", d)
        assert self.size == len(d)
        self.sec = {}
        for i in range(cnt):
            sid, rs, off, ln, crc, _ = struct.unpack_from("<IIQQII", d, 32 + 32 * i)
            assert off % 16 == 0 and zlib.crc32(d[off:off + ln]) == crc
            assert rs == 0 or ln % rs == 0
            self.sec[NAMES[sid]] = (rs, d[off:off + ln])
        self.meta = json.loads(self.sec["METADATA"][1])

    def rows(self, name, fmt):
        rs, b = self.sec[name]
        assert struct.calcsize(fmt) == rs
        return list(struct.iter_unpack(fmt, b))

    def u32s(self, name):
        return [x for (x,) in self.rows(name, "<I")]

    def string(self, off):
        b = self.sec["STRINGS"][1]
        ln = struct.unpack_from("<H", b, off)[0]
        return b[off + 2:off + 2 + ln].decode()

    def edges(self):
        keys = "target weight length_dm geom_first attr label geom_count flags road_class speed res".split()
        out = [dict(zip(keys, r)) for r in self.rows("EDGES", "<IIIIIIHHBBH")]
        first = self.u32s("FWD_FIRST_OUT")
        for u in range(self.n):
            for e in range(first[u], first[u + 1]):
                out[e]["source"] = u
        for e, w in zip(out, [x for (x,) in self.rows("EDGE_WAY_IDS", "<Q")]):
            e["way"] = w
        return out

    def attr(self, i):
        keys = "h w l wt wt_hgv axle access lanes tl_count tl_first cond_first cond_count both_ways".split()
        return dict(zip(keys, self.rows("EDGE_ATTRS", "<6HHBBIIHB5x")[i]))
