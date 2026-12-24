"""Pass 1: read the OSM file once (pyosmium) and turn kept ways, tagged nodes and restriction
relations into plain arrays/tuples. All tag interpretation lives here; geometry is in graph.py."""
import re
from array import array
from collections import Counter

import osmium

from . import country as C
from . import tags as T

# class code per graph.md; service is kept except parking aisles and driveways.
CLASS = {"motorway": 0, "trunk": 1, "primary": 2, "secondary": 3, "tertiary": 4, "unclassified": 5,
         "residential": 6, "living_street": 7, "service": 8}
CLASS_NAMES = {v: k for k, v in CLASS.items()}
SKIP_SERVICE = {"parking_aisle", "driveway", "drive-through", "emergency_access"}
NO_ACCESS = {"no", "private", "agricultural", "forestry"}
BLOCKING = {"bollard", "block", "jersey_barrier", "cycle_barrier", "chain", "debris", "log"}
# edge flag bits (graph.md)
F_FERRY = 1 << 4
FERRY_KMH = 12  # route=ferry without a usable `duration`: a slow average speed
F_LINK, F_ROUNDABOUT, F_TOLL, F_TUNNEL, F_BRIDGE, F_SPEEDTAG, F_ONEWAY = 1 << 1, 1 << 2, 1 << 3, 1 << 5, 1 << 6, 1 << 7, 1 << 10
F_MPH = 1 << 11  # maxspeed tagged in mph (graph 1.2)
# FEATURES types (graph.md 1.2)
FEATURE = {"stop": 1, "give_way": 2, "traffic_signals": 3, "level_crossing": 4, "traffic_calming": 5, "hazard": 6,
           "speed_camera": 7}

COND_KEYS = {"access": 0, "motor_vehicle": 0, "motorcar": 0, "hgv": 1, "hgv_articulated": 2, "maxweight": 3,
             "maxweight:hgv": 4, "maxweightrating:hgv": 4, "maxheight": 5, "maxlength": 6, "maxspeed": 7}
ACCESS_COND_KEYS = (0, 1, 2)


def classify(t):
    """Way tags (dict) -> (ferry, link, base class, direction) of a way the graph keeps, or None. Direction: 1 as drawn, -1 against, 0 both."""
    ferry = t.get("route") == "ferry"
    hw = t.get("highway", "") if not ferry else "ferry"
    link = hw.endswith("_link")
    base = hw[:-5] if link else hw
    if ferry:  # car ferries only: an explicit motor-vehicle yes, no access ban
        if next((t[k] for k in ("motorcar", "motor_vehicle", "vehicle") if k in t), None) not in ("yes", "designated", "permissive") \
                or t.get("access") in NO_ACCESS:
            return None
    elif base not in CLASS or t.get("area") == "yes" or (base == "service" and t.get("service") in SKIP_SERVICE):
        return None
    if not ferry and next((t[k] for k in ("motorcar", "motor_vehicle", "vehicle", "access") if k in t), None) in NO_ACCESS:
        return None
    ow = t.get("oneway")
    # `reversible` roads stay in the graph (some are the only way in, such as ferry terminal lanes): the engine keeps off
    # them with a reason, using the list scripts/ww/timed_roads.py makes from the same data.
    if ow in ("yes", "true", "1"):
        d = 1
    elif ow in ("-1", "reverse"):
        d = -1
    elif ow == "no" or ferry:
        d = 0
    else:
        d = 1 if (base == "motorway" or t.get("junction") in ("roundabout", "circular")) else 0
    return ferry, link, base, d


def blocks_cars(t):
    """A node's tags: is it a barrier that motor vehicles cannot pass?"""
    return t.get("barrier") in BLOCKING and t.get("motor_vehicle") not in ("yes", "permissive", "designated") \
        and t.get("access") not in ("yes", "permissive", "designated")


class Pool:
    """String pool (offset 0 = empty string) plus deduplicated tables built during parsing."""

    def __init__(self):
        self.blob = bytearray(b"\0\0")
        self.idx = {"": 0}

    def add(self, s):
        if s not in self.idx:
            b = s.encode()[:65535]
            self.idx[s] = len(self.blob)
            self.blob += len(b).to_bytes(2, "little") + b
        return self.idx[s]


class Table:
    """Interning table; entry 0 is the empty record."""

    def __init__(self, empty):
        self.items, self.idx = [empty], {empty: 0}

    def add(self, x):
        i = self.idx.get(x)
        if i is None:
            i = self.idx[x] = len(self.items)
            self.items.append(x)
        return i


EMPTY_ATTR = (0, 0, 0, 0, 0, 0, 0, 0, (), (), 0)  # h w l wt wt_hgv axle access lanes turn_lanes conds both_ways


class Raw:
    def __init__(self, country="US", bare_mph=None):
        self.country = country
        self.bare_mph = country in C.MPH_COUNTRIES if bare_mph is None else bare_mph
        self.road_kmh, self.link_kmh = C.defaults_kmh(country)
        self.pool, self.cnt = Pool(), Counter()
        self.attrs, self.labels = Table(EMPTY_ATTR), Table((0,) * 6)  # LABELS 4 + LABEL_SIGNS 2
        self.refs, self.xs, self.ys = array("q"), array("i"), array("i")
        self.ways = []          # (id, nrefs, dir, cls, fl_f, fl_b, spd_f, spd_b, attr_f, attr_b, lab_f, lab_b)
        self.way_nodeh = {}     # way index -> [(global ref position, cm)]
        self.nflags, self.nheight, self.njref, self.blocked = {}, {}, {}, set()
        self.nfeat = {}         # OSM node id -> [(FEATURE type, direction 'f'/'b'/'all'/None, detail string offset)]
        self.restrictions = []  # (id, tags dict, [(type, ref, role)])
        self.timestamp = None
        self.bbox = None

    # ---- nodes ----------------------------------------------------------------------------
    def node(self, n):
        t = n.tags
        hw, flags = t.get("highway"), 0
        flags |= {"traffic_signals": 1, "stop": 2, "give_way": 4, "mini_roundabout": 8}.get(hw, 0)
        if blocks_cars(t):
            flags |= 16
            self.blocked.add(n.id)
        if flags:
            self.nflags[n.id] = flags
        d = T.parse_direction(t.get("direction"))
        feats = []
        if hw in ("stop", "give_way"):
            feats.append((hw, "all" if t.get("stop") == "all" else d, t.get("stop", "")))
        elif hw == "traffic_signals":
            feats.append((hw, T.parse_direction(t.get("traffic_signals:direction")) or "all", t.get("traffic_signals", "")))
        elif hw == "speed_camera":
            feats.append((hw, d, t.get("maxspeed", "")))
        if t.get("railway") == "level_crossing":
            feats.append(("level_crossing", "all", t.get("crossing:barrier", "")))
        if t.get("traffic_calming", "no") != "no":
            feats.append(("traffic_calming", "all", t["traffic_calming"]))
        if t.get("hazard", "no") != "no":
            feats.append(("hazard", d, t["hazard"]))
        for f in feats:
            self.cnt["feature_" + f[0]] += 1
            if f[0] in ("stop", "give_way"):
                self.cnt[f"feature_{f[0]}_direction_{f[1] or 'untagged'}"] += 1
            self._feat(n.id, f)
        if "maxheight" in t:
            self.nheight[n.id] = t["maxheight"]
        jr = t.get("junction:ref") or (t.get("ref") if hw == "motorway_junction" else None)  # exit number
        if jr:
            self.njref[n.id] = jr

    def _feat(self, nid, f):
        self.nfeat.setdefault(nid, []).append((FEATURE[f[0]], f[1], self.pool.add(f[2])))

    # ---- ways -----------------------------------------------------------------------------
    def way(self, w):
        t = {x.k: x.v for x in w.tags}
        kind = classify(t)
        if kind is None:
            return
        ferry, link, base, d = kind
        refs, xs, ys = [], [], []
        for nd in w.nodes:
            loc = nd.location
            if not loc.valid():
                return
            refs.append(nd.ref); xs.append(loc.x); ys.append(loc.y)
        if len(refs) < 2:
            return
        wflags = (F_LINK if link else 0) | (F_ROUNDABOUT if t.get("junction") in ("roundabout", "circular") else 0)
        wflags |= F_TOLL if t.get("toll") == "yes" else 0
        wflags |= F_FERRY if ferry else 0
        wflags |= F_TUNNEL if t.get("tunnel", "no") != "no" else 0
        wflags |= F_BRIDGE if t.get("bridge", "no") != "no" else 0
        per = []
        for dn in ("forward", "backward"):
            ms = self._dtag(t, "maxspeed", dn)
            kmh = T.parse_speed(ms, self.bare_mph, C.ZONES)
            if ms and kmh is None and ms.strip().lower() not in ("none", "signals", "walk", "variable"):
                self.cnt["unparsed_maxspeed"] += 1
            tagged = kmh is not None
            if ferry:  # a tagged `duration` goes to graph.py as a negative speed (-seconds); it knows the way length
                kmh = -(T.parse_duration(t.get("duration", "")) or -FERRY_KMH)
            elif kmh is None:
                kmh = self.link_kmh.get(base, self.road_kmh[base]) if link else self.road_kmh[base]
            fl = wflags | (F_SPEEDTAG if tagged else 0) | (F_ONEWAY if d else 0)
            fl |= F_MPH if tagged and T.speed_is_mph(ms, self.bare_mph) else 0
            lab = (self.pool.add(t.get("name", "")), self.pool.add(t.get("ref", "")),
                   self.pool.add(self._dtag(t, "destination", dn) or ""), 0,
                   self.pool.add(self._dtag(t, "destination:ref", dn) or ""),
                   self.pool.add(self._dtag(t, "destination:street", dn) or ""))
            per.append((fl, kmh, self.attrs.add(self._attr(t, dn, d != 0)), self.labels.add(lab)))
        pos0 = len(self.refs)
        nh = [(pos0 + i, c) for i, r in enumerate(refs) if r in self.nheight
              and (c := self._limit(self.nheight[r], "len"))]
        if nh:
            self.way_nodeh[len(self.ways)] = nh
        self.refs.extend(refs); self.xs.extend(xs); self.ys.extend(ys)
        self.ways.append((w.id, len(refs), d, 255 if ferry else CLASS[base], per[0][0], per[1][0], per[0][1], per[1][1],
                          per[0][2], per[1][2], per[0][3], per[1][3]))

    @staticmethod
    def _dtag(t, key, dn, suf=""):
        return t.get(f"{key}:{dn}{suf}") or t.get(key + suf)

    def _limit(self, v, kind):
        if v is None:
            return 0
        r = T.parse_len(v) if kind == "len" else T.parse_weight(v)
        if r is None:
            self.cnt["unparsed_limits"] += 1
            return 0
        return r

    def _attr(self, t, dn, oneway):
        g = lambda k, suf="": self._dtag(t, k, dn, suf)
        pos = lambda *xs: min((x for x in xs if x), default=0)
        h = pos(self._limit(g("maxheight"), "len"), self._limit(g("maxheight:physical"), "len"))
        wd = pos(self._limit(g("maxwidth"), "len"), self._limit(g("maxwidth:physical"), "len"))
        ln = self._limit(g("maxlength"), "len")
        wt = self._limit(g("maxweight"), "wt")
        wh = pos(self._limit(g("maxweight:hgv"), "wt"), self._limit(g("maxweightrating:hgv"), "wt"))
        ax = self._limit(g("maxaxleload"), "wt")
        acc = 0
        hgv = g("hgv")
        acc |= 1 if hgv == "no" else 2 if hgv in ("destination", "delivery") else 0
        acc |= 4 if next((t[k] for k in ("motorcar", "motor_vehicle", "access") if k in t), None) in (
            "destination", "delivery", "customers") else 0
        acc |= (8 if g("hgv_articulated") == "no" else 0) | (16 if g("hazmat") == "no" else 0) \
            | (32 if hgv == "designated" else 0)
        lanes = T.parse_int(t.get(f"lanes:{dn}") or t.get("lanes")) if oneway else T.split_lanes(t)[dn == "backward"]
        tl = t.get(f"turn:lanes:{dn}") or (t.get("turn:lanes") if oneway else None)
        conds = []
        for key, code in COND_KEYS.items():
            cv = g(key, ":conditional")
            if cv:
                conds += self._conditionals(cv, code)
        return (h, wd, ln, wt, wh, ax, acc, lanes, T.parse_turn_lanes(tl) if tl else (), tuple(conds),
                T.parse_int(t.get("lanes:both_ways")) if not oneway else 0)

    def _conditionals(self, s, key):
        """-> list of rule tuples (key, vehicle_cond, parse, value, threshold, mask|None, raw)."""
        out = []
        for rule in T.split_rules(s):
            val, sep, cond = rule.partition("@")
            val = val.strip().lower()
            if not sep:
                continue
            vc, thr, mask, bad = T.parse_condition(cond)
            if key in ACCESS_COND_KEYS:
                v = T.ACCESS_VALUE.get(val)
            else:
                v = T.parse_speed(val, self.bare_mph, C.ZONES) if key == 7 else \
                    T.parse_weight(val) if key in (3, 4) else T.parse_len(val)
                v = None if v in (None, 0) else int(round(v))
            if v is None:  # unknown value: skip rather than guess (never open a road)
                self.cnt["unparsed_conditionals"] += 1
                continue
            if bad:
                self.cnt["unparsed_conditionals"] += 1
            out.append((key, vc, bad, v, thr, mask, rule))
        return out

    # ---- relations ------------------------------------------------------------------------
    def relation(self, r):
        t = {x.k: x.v for x in r.tags}
        if t.get("type") == "restriction":
            self.restrictions.append((r.id, t, [(m.type, m.ref, m.role) for m in r.members]))
        elif t.get("type") == "enforcement" and t.get("enforcement") in ("maxspeed", "average_speed"):
            # the `from` node is on the road where enforcement starts (the `device` is often beside it)
            nodes = {m.role: m.ref for m in r.members if m.type == "n"}
            ref = nodes.get("from") or nodes.get("device")
            self.cnt["enforcement_relations"] += 1
            if ref:
                self._feat(ref, ("speed_camera", None, t.get("maxspeed", "")))


def read(path, country, bare_mph=None):
    raw = Raw(country, bare_mph)
    fp = osmium.FileProcessor(path, osmium.osm.NODE | osmium.osm.WAY | osmium.osm.RELATION).with_locations("flex_mem")
    fp = fp.with_filter(osmium.filter.KeyFilter("highway", "route", "barrier", "maxheight", "junction:ref", "type", "railway",
                                                  "traffic_calming", "hazard"))
    for o in fp:
        if o.is_way():
            raw.way(o)
        elif o.is_node():
            raw.node(o)
        elif o.is_relation():
            raw.relation(o)
    try:
        raw.timestamp = osmium.io.Reader(path).header().get("osmosis_replication_timestamp") or None
    except Exception:
        pass
    return raw
