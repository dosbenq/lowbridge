"""LB-029: list Triangle junctions where a way tagged with turn:lanes ends, with the ways leaving that node.

Usage (from repo root): uv run python -I scripts/m3/lb029_junctions.py data/osm/north-carolina-latest.osm.pbf out.json
Lanes (OSM convention) describe the end of the way in the travel direction, so the junction is the way's last node
(forward) or first node (backward). Each junction lists every highway way through that node with the bearing out of it.
"""
import json
import math
import sys

import osmium

BBOX = (-79.10, 35.75, -78.60, 36.05)  # Durham, Chapel Hill, Raleigh
ROADS = {"motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential",
         "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link"}


def bearing(a, b):
    y = math.sin(math.radians(b[1] - a[1])) * math.cos(math.radians(b[0]))
    x = math.cos(math.radians(a[0])) * math.sin(math.radians(b[0])) - \
        math.sin(math.radians(a[0])) * math.cos(math.radians(b[0])) * math.cos(math.radians(b[1] - a[1]))
    return round(math.degrees(math.atan2(y, x)) % 360)


def main(pbf, out):
    tagged, ways = [], {}
    for w in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations():
        if not w.is_way():
            continue
        t = dict(w.tags)
        if t.get("highway") not in ROADS:
            continue
        pts = [(n.lat, n.lon) for n in w.nodes]
        ids = [n.ref for n in w.nodes]
        if not any(BBOX[1] <= la <= BBOX[3] and BBOX[0] <= lo <= BBOX[2] for la, lo in pts):
            continue
        ways[w.id] = (t, ids, pts)
        oneway = t.get("oneway") in ("yes", "1", "-1") or t.get("highway") == "motorway" or t.get("junction") == "roundabout"
        for dn, tag in (("forward", "turn:lanes:forward"), ("backward", "turn:lanes:backward"), ("forward", "turn:lanes")):
            if tag in t and (tag != "turn:lanes" or oneway):
                rev = (dn == "backward") != (t.get("oneway") == "-1")
                tagged.append((w.id, tag, rev))
    by_node = {}
    for wid, (t, ids, pts) in ways.items():
        for i, n in enumerate(ids):
            by_node.setdefault(n, []).append((wid, i))
    res = []
    for wid, tag, rev in tagged:
        t, ids, pts = ways[wid]
        end, prev = (0, 1) if rev else (len(ids) - 1, len(ids) - 2)
        node = ids[end]
        legs = []
        for ow, i in by_node.get(node, []):
            ot, oids, opts = ways[ow]
            for j in (i - 1, i + 1):
                if 0 <= j < len(oids) and not (ow == wid and j == prev):
                    legs.append({"way": ow, "highway": ot.get("highway"), "name": ot.get("name", ""), "ref": ot.get("ref", ""),
                                 "oneway": ot.get("oneway", ""), "out_bearing": bearing(opts[i], opts[j]),
                                 "toward_node": oids[j], "toward": opts[j], "lanes_here": ot.get(tag, "")})
        if not legs:
            continue
        res.append({"way": wid, "tag": tag, "value": t[tag], "highway": t.get("highway"), "name": t.get("name", ""),
                    "ref": t.get("ref", ""), "node": node, "at": pts[end], "approach_from": pts[prev],
                    "in_bearing": bearing(pts[prev], pts[end]), "way_start": pts[-1] if rev else pts[0], "legs": legs})
    json.dump(res, open(out, "w"), indent=1)
    print(len(res), "junctions")


if __name__ == "__main__":
    main(*sys.argv[1:3])
