"""LB-002: find Gregson Street ways crossing a railway bridge near the Durham 11'8" bridge.

Usage:
  uv run python -I scripts/stage0/lb-002/gregson.py PATH
Prints one JSON document to stdout.
"""
import datetime
import json
import math
import sys

import osmium

TARGET_LAT, TARGET_LON = 35.9975, -78.9065
BOX = 0.015  # degrees, roughly +/-1.6 km


def dist_m(lat1, lon1, lat2, lon2):
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def in_box(lat, lon):
    return abs(lat - TARGET_LAT) <= BOX and abs(lon - TARGET_LON) <= BOX


def to_xy(lat, lon):
    k = math.cos(math.radians(TARGET_LAT))
    return ((lon - TARGET_LON) * k, lat - TARGET_LAT)


def seg_cross(p1, p2, p3, p4):
    def orient(a, b, c):
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
    d1, d2 = orient(p3, p4, p1), orient(p3, p4, p2)
    d3, d4 = orient(p1, p2, p3), orient(p1, p2, p4)
    if ((d1 > 0) != (d2 > 0)) and ((d3 > 0) != (d4 > 0)) and d1 and d2 and d3 and d4:
        t = d1 / (d1 - d2)
        return (p1[0] + t * (p2[0] - p1[0]), p1[1] + t * (p2[1] - p1[1]))
    return None


def crossings(way_a, way_b):
    """Return crossing points (lat, lon) between two polylines given as lists of (lat, lon)."""
    out = []
    xa = [to_xy(*p) for p in way_a]
    xb = [to_xy(*p) for p in way_b]
    for i in range(len(xa) - 1):
        for j in range(len(xb) - 1):
            x = seg_cross(xa[i], xa[i + 1], xb[j], xb[j + 1])
            if x is not None:
                k = math.cos(math.radians(TARGET_LAT))
                out.append((round(TARGET_LAT + x[1], 7), round(TARGET_LON + x[0] / k, 7)))
    return out


class H(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.gregson = []
        self.rail_bridges = []
        self.highways_in_box = []
        self.maxheight_nodes = []

    def node(self, n):
        if not n.location.valid() or not in_box(n.location.lat, n.location.lon):
            return
        tags = {t.k: t.v for t in n.tags}
        mh = {k: v for k, v in tags.items() if k.startswith("maxheight")}
        if mh:
            self.maxheight_nodes.append({
                "node_id": n.id,
                "lat": round(n.location.lat, 7),
                "lon": round(n.location.lon, 7),
                "tags": tags,
            })

    def way(self, w):
        pts = [(n.location.lat, n.location.lon) for n in w.nodes if n.location.valid()]
        if len(pts) < 2:
            return
        if not any(in_box(la, lo) for la, lo in pts):
            return
        tags = {t.k: t.v for t in w.tags}
        rec = {"way_id": w.id, "tags": tags, "coords": pts}
        if "gregson" in tags.get("name", "").lower():
            self.gregson.append(rec)
        if "railway" in tags and "bridge" in tags:
            self.rail_bridges.append(rec)
        if "highway" in tags:
            self.highways_in_box.append(rec)


def strip(rec):
    return {
        "way_id": rec["way_id"],
        "tags": rec["tags"],
        "node_count": len(rec["coords"]),
        "coords": [{"lat": round(a, 7), "lon": round(b, 7)} for a, b in rec["coords"]],
    }


def main():
    path = sys.argv[1]
    h = H()
    h.apply_file(path, locations=True)

    gregson_hits = []
    for g in h.gregson:
        for rb in h.rail_bridges:
            pts = crossings(g["coords"], rb["coords"])
            for p in pts:
                gregson_hits.append({"gregson_way_id": g["way_id"], "rail_bridge_way_id": rb["way_id"],
                                     "crossing_lat": p[0], "crossing_lon": p[1],
                                     "distance_to_target_m": round(dist_m(TARGET_LAT, TARGET_LON, p[0], p[1]), 1)})

    hw_rail = []
    if not gregson_hits:
        for hw in h.highways_in_box:
            for rb in h.rail_bridges:
                pts = crossings(hw["coords"], rb["coords"])
                for p in pts:
                    hw_rail.append({"highway_way_id": hw["way_id"], "name": hw["tags"].get("name"),
                                    "rail_bridge_way_id": rb["way_id"],
                                    "crossing_lat": p[0], "crossing_lon": p[1],
                                    "distance_to_target_m": round(dist_m(TARGET_LAT, TARGET_LON, p[0], p[1]), 1)})

    anchor = None
    if gregson_hits:
        best = min(gregson_hits, key=lambda x: x["distance_to_target_m"])
        anchor = (best["crossing_lat"], best["crossing_lon"])
    anchor_label = "gregson_rail_crossing" if anchor else "target_coordinate"
    if anchor is None:
        anchor = (TARGET_LAT, TARGET_LON)
    nodes = sorted(
        ({**n, "distance_to_anchor_m": round(dist_m(anchor[0], anchor[1], n["lat"], n["lon"]), 1)}
         for n in h.maxheight_nodes),
        key=lambda n: n["distance_to_anchor_m"])

    out = {
        "script": "scripts/stage0/lb-002/gregson.py",
        "file": path,
        "generated_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "target": {"lat": TARGET_LAT, "lon": TARGET_LON},
        "search_box_deg": BOX,
        "gregson_ways_in_box": [strip(g) for g in h.gregson],
        "railway_bridge_ways_in_box": [{"way_id": r["way_id"], "tags": r["tags"]} for r in h.rail_bridges],
        "gregson_rail_bridge_crossings": gregson_hits,
        "fallback_highway_rail_bridge_crossings": hw_rail if not gregson_hits else [],
        "anchor": {"label": anchor_label, "lat": anchor[0], "lon": anchor[1]},
        "maxheight_nodes_in_box_by_distance": nodes,
    }
    json.dump(out, sys.stdout, indent=2, ensure_ascii=False)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
