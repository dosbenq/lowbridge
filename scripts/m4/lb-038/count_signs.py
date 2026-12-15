"""LB-038: measure sign and warning coverage in OSM extracts.

Usage:
  uv run python -I scripts/m4/lb-038/count_signs.py NAME=PATH [NAME=PATH ...]

For each extract writes results/m4/lb-038-<NAME>.json (one pass per file,
all scopes computed together). NAME=north-carolina also gets a "triangle"
scope (bbox below). Prints a one-line summary per scope to stderr.

Definitions
  major road   : highway in motorway, trunk, primary, secondary, tertiary
                 and their _link variants.
  length       : haversine length of consecutive node pairs of a way, using
                 node coordinates from the locations index. Only segments
                 whose two endpoints both lie inside the scope bbox count
                 (no bbox = whole extract). Segments are not clipped further.
  scope membership for point tags (nodes, and ways with any node in bbox):
                 a node is in scope if its coordinate is inside the bbox; a
                 way is in scope if any of its nodes is inside the bbox.
  enforcement relations: relations tagged type=enforcement. Whole-extract
                 count always. For the triangle scope, a relation counts if
                 a member node is a speed camera / enforcement node inside
                 the bbox or a member way is in scope.
"""
import collections
import datetime
import json
import math
import os
import re
import sys
import time

import osmium

MAJOR = {
    "motorway", "trunk", "primary", "secondary", "tertiary",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
}
SIZE_KEYS = ["maxheight", "maxweight", "maxwidth"]
CLOCK = re.compile(r"\d{1,2}[:.]\d{2}")
TRIANGLE = (-79.25, 35.55, -78.45, 36.20)  # minlon, minlat, maxlon, maxlat
REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
OUT_DIR = os.path.join(REPO, "results", "m4")


def inside(lon, lat, bb):
    return bb is None or (bb[0] <= lon <= bb[2] and bb[1] <= lat <= bb[3])


def haversine(lon1, lat1, lon2, lat2):
    r = 6371008.8
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def new_stats(bb):
    return {
        "bbox": bb,
        "counts": collections.defaultdict(lambda: {"node": 0, "way": 0}),
        "hazard_values": collections.Counter(),
        "conditional_values": collections.Counter(),
        "stop_gw": {
            "stop": {"nodes": 0, "nodes_with_direction": 0},
            "give_way": {"nodes": 0, "nodes_with_direction": 0},
        },
        "highway_ways": 0,
        "size": {"all": {k: 0 for k in SIZE_KEYS}, "major": {k: 0 for k in SIZE_KEYS}},
        "major_ways": 0,
        "major_ways_with_maxspeed": 0,
        "major_length_m": 0.0,
        "major_maxspeed_length_m": 0.0,
        "major_crossing_tagged_ways": 0,
        "enf_relations_in_scope": 0,
    }


def tally(st, kind, tags):
    c = st["counts"]

    def add(label):
        c[label][kind] += 1

    hw = tags.get("highway")
    if hw in ("stop", "give_way", "traffic_signals", "speed_camera", "crossing"):
        add(f"highway={hw}")
    if tags.get("railway") == "level_crossing":
        add("railway=level_crossing")
    if "traffic_calming" in tags:
        add("traffic_calming=*")
    if "hazard" in tags:
        add("hazard=*")
        st["hazard_values"][tags["hazard"]] += 1
    if tags.get("hazard") == "school_zone":
        add("hazard=school_zone")
    if "enforcement" in tags:
        add("enforcement=*")
    if "maxspeed:conditional" in tags:
        v = tags["maxspeed:conditional"]
        add("maxspeed:conditional=*")
        st["conditional_values"][v] += 1
        if CLOCK.search(v):
            add("maxspeed:conditional with clock time")
        if "school" in v.lower():
            add("maxspeed:conditional mentions school")
    if any("school" in k.lower() or "school" in v.lower() for k, v in tags.items()):
        add("any key/value mentioning school")
    if kind == "node" and hw in ("stop", "give_way"):
        g = st["stop_gw"][hw]
        g["nodes"] += 1
        if any(k == "direction" or k.endswith(":direction") or k.startswith("direction") for k in tags):
            g["nodes_with_direction"] += 1


def dict_tags(t):
    return {x.k: x.v for x in t} if len(t) else {}


class Scan(osmium.SimpleHandler):
    def __init__(self, scopes):
        super().__init__()
        self.scopes = scopes  # list of (name, bbox)
        self.s = {name: new_stats(bb) for name, bb in scopes}
        self.cam_nodes = {name: set() for name, bb in scopes if bb is not None}
        self.ways_in = {name: set() for name, bb in scopes if bb is not None}
        self.enf_total = 0
        self.enf_member_types = collections.Counter()
        self.enf_scope_hits = collections.Counter()

    def node(self, n):
        if not len(n.tags):
            return
        loc = n.location
        if not loc.valid():
            return
        tags = dict_tags(n.tags)
        for name, bb in self.scopes:
            if inside(loc.lon, loc.lat, bb):
                tally(self.s[name], "node", tags)
                if name in self.cam_nodes and (
                    tags.get("highway") == "speed_camera" or "enforcement" in tags
                ):
                    self.cam_nodes[name].add(n.id)

    def way(self, w):
        coords = []
        for nd in w.nodes:
            loc = nd.location
            coords.append((loc.lon, loc.lat) if loc.valid() else None)
        tags = dict_tags(w.tags)
        hw = tags.get("highway")
        for name, bb in self.scopes:
            st = self.s[name]
            if bb is None:
                in_scope = any(c is not None for c in coords)
            else:
                in_scope = any(c is not None and inside(c[0], c[1], bb) for c in coords)
            if not in_scope:
                continue
            if name in self.ways_in:
                self.ways_in[name].add(w.id)
            if tags:
                tally(st, "way", tags)
            if not hw:
                continue
            st["highway_ways"] += 1
            for k in SIZE_KEYS:
                if k in tags:
                    st["size"]["all"][k] += 1
            if hw not in MAJOR:
                continue
            st["major_ways"] += 1
            if "maxspeed" in tags:
                st["major_ways_with_maxspeed"] += 1
            if "crossing" in tags:
                st["major_crossing_tagged_ways"] += 1
            for k in SIZE_KEYS:
                if k in tags:
                    st["size"]["major"][k] += 1
            for i in range(len(coords) - 1):
                a, b = coords[i], coords[i + 1]
                if a is None or b is None:
                    continue
                if bb is not None and not (inside(a[0], a[1], bb) and inside(b[0], b[1], bb)):
                    continue
                d = haversine(a[0], a[1], b[0], b[1])
                st["major_length_m"] += d
                if "maxspeed" in tags:
                    st["major_maxspeed_length_m"] += d

    def relation(self, r):
        tags = dict_tags(r.tags)
        if tags.get("type") != "enforcement":
            return
        self.enf_total += 1
        members = list(r.members)
        for m in members:
            self.enf_member_types[m.type] += 1
        for name, bb in self.scopes:
            if bb is None:
                continue
            hit = False
            for m in members:
                if m.type == "n" and m.ref in self.cam_nodes[name]:
                    hit = True
                elif m.type == "w" and m.ref in self.ways_in[name]:
                    hit = True
                if hit:
                    break
            if hit:
                self.s[name]["enf_relations_in_scope"] += 1


def finish(name, st):
    def pct(a, b):
        return round(100.0 * a / b, 3) if b else None

    counts = {k: {"node": v["node"], "way": v["way"], "total": v["node"] + v["way"]}
              for k, v in sorted(st["counts"].items())}
    gw = {}
    for k, g in st["stop_gw"].items():
        gw[k] = dict(g, direction_share_pct=pct(g["nodes_with_direction"], g["nodes"]))
    maj_len_km = st["major_length_m"] / 1000.0
    ms_len_km = st["major_maxspeed_length_m"] / 1000.0
    return {
        "scope": name,
        "bbox_minlon_minlat_maxlon_maxlat": st["bbox"],
        "highway_ways_in_scope": st["highway_ways"],
        "major_road": {
            "ways": st["major_ways"],
            "ways_with_maxspeed": st["major_ways_with_maxspeed"],
            "way_share_with_maxspeed_pct": pct(st["major_ways_with_maxspeed"], st["major_ways"]),
            "length_km": round(maj_len_km, 3),
            "maxspeed_length_km": round(ms_len_km, 3),
            "length_share_with_maxspeed_pct": pct(st["major_maxspeed_length_m"], st["major_length_m"]),
            "ways_with_crossing_tag": st["major_crossing_tagged_ways"],
        },
        "point_and_way_tags": counts,
        "stop_give_way_direction": gw,
        "size_limits": {
            "all_highway_ways": {k: {"ways": v, "share_of_highway_ways_pct": pct(v, st["highway_ways"])}
                                  for k, v in st["size"]["all"].items()},
            "major_ways": {k: {"ways": v, "share_of_major_ways_pct": pct(v, st["major_ways"])}
                           for k, v in st["size"]["major"].items()},
        },
        "hazard_values_top20": st["hazard_values"].most_common(20),
        "maxspeed_conditional_top20": st["conditional_values"].most_common(20),
        "maxspeed_conditional_distinct": len(st["conditional_values"]),
        "enforcement_relations_in_scope": st["enf_relations_in_scope"] if st["bbox"] is not None else None,
    }


def run(name, path):
    t0 = time.time()
    scopes = [("full", None)]
    if name == "north-carolina":
        scopes = [("full", None), ("triangle", TRIANGLE)]
    h = Scan(scopes)
    h.apply_file(path, locations=True)
    out_scopes = []
    for sname, _ in scopes:
        res = finish(sname, h.s[sname])
        if sname == "full":
            res["enforcement_relations_whole_extract"] = h.enf_total
            res["enforcement_member_types"] = dict(h.enf_member_types)
        out_scopes.append(res)
        print(f"[{name}/{sname}] major_len_km={res['major_road']['length_km']} "
              f"maxspeed_share_pct={res['major_road']['length_share_with_maxspeed_pct']} "
              f"secs={time.time() - t0:.0f}", file=sys.stderr)
    return {
        "region": name,
        "file": os.path.basename(path),
        "file_bytes": os.path.getsize(path),
        "scopes": out_scopes,
    }


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    for arg in sys.argv[1:]:
        name, _, path = arg.partition("=")
        doc = run(name, path)
        doc["script"] = "scripts/m4/lb-038/count_signs.py"
        doc["generated_utc"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        out = os.path.join(OUT_DIR, f"lb-038-{name}.json")
        with open(out, "w", encoding="utf-8") as f:
            json.dump(doc, f, indent=2, ensure_ascii=False)
            f.write("\n")
        print(f"wrote {out}", file=sys.stderr)


if __name__ == "__main__":
    main()
