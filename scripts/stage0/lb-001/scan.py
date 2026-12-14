"""LB-001 scan: one pass over a region .pbf for the Durham-Raleigh-Chapel Hill box.

Usage (from repo root):
  uv run python -I scripts/stage0/lb-001/scan.py <region.osm.pbf> <out.json>

Part 1 (coverage): for highway in motorway/trunk/primary/secondary and their
*_link variants, total length (haversine over node coordinates, whole way, no
clipping) and the length/share carried by tag groups a-d.
A way is inside if any of its nodes lies in BBOX.

Part 2 (lane-trap candidates): join each in-box way W of the 8 classes to its
single same-road predecessor P (P's last node == W's first node; same name or
ref; P also in the 8 classes). Two verdicts:
  tagged:     W's travel-direction turn:lanes list holds a turn-only lane
              (left/right/slight_*/sharp_* only, no through), through(P) > through(W),
              and total lanes(W) <= total lanes(P) (rejects pure bay additions).
  inferable:  neither way has a turn:lanes list; both are oneway=yes/-1 with
              integer lanes; lanes(P) > lanes(W).
through(way): lanes with '' or a token 'through'/'none' from its turn:lanes
list; if no list and oneway=yes/-1, the lanes count; otherwise unknown.
"""
import json
import math
import os
import sys
from collections import defaultdict

import osmium

BBOX = (-79.15, 35.70, -78.45, 36.10)  # min_lon, min_lat, max_lon, max_lat
R = 6371008.8
MAIN = ["motorway", "trunk", "primary", "secondary"]
CLASSES = MAIN + [c + "_link" for c in MAIN]
TURN_ONLY = {"left", "right", "slight_left", "slight_right", "sharp_left", "sharp_right"}
KEEP_TAGS = ("name", "ref", "highway", "oneway", "lanes", "turn:lanes",
             "turn:lanes:forward", "turn:lanes:backward")
GROUPS = {
    "a_lanes": lambda t: "lanes" in t,
    "b_turn_lanes": lambda t: "turn:lanes" in t,
    "c_turn_lanes_directional": lambda t: "turn:lanes:forward" in t or "turn:lanes:backward" in t,
    "d_b_or_c": lambda t: "turn:lanes" in t or "turn:lanes:forward" in t or "turn:lanes:backward" in t,
}
CORRIDOR_REFS = {"US 15", "US 501", "NC 54", "NC 147"}
CORRIDOR_NAMES = ["Glenwood", "Capital Blvd", "Capital Boulevard", "Wade Ave", "Wade Avenue", "Durham Freeway"]


def haversine(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(a))


def in_box(lat, lon):
    return BBOX[0] <= lon <= BBOX[2] and BBOX[1] <= lat <= BBOX[3]


class Scan(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.ways = {}          # id -> record, highway ways with a node in box
        self.n_hw_all = 0
        self.n_no_loc = 0
        self.cov = {c: {"ways": 0, "m": 0.0, "groups": {g: {"ways": 0, "m": 0.0} for g in GROUPS}}
                    for c in CLASSES}

    def way(self, w):
        hw = w.tags.get("highway")
        if hw is None:
            return
        self.n_hw_all += 1
        pts = []
        for n in w.nodes:
            try:
                pts.append((n.ref, n.lat, n.lon))
            except osmium.InvalidLocationError:
                self.n_no_loc += 1
                return
        if not any(in_box(lat, lon) for _, lat, lon in pts):
            return
        tags = {k: w.tags[k] for k in KEEP_TAGS if k in w.tags}
        length = sum(haversine(a[1], a[2], b[1], b[2]) for a, b in zip(pts, pts[1:]))
        self.ways[w.id] = {
            "id": w.id, "highway": hw, "tags": tags, "length_m": length,
            "first": {"node": pts[0][0], "lat": pts[0][1], "lon": pts[0][2]},
            "last": {"node": pts[-1][0], "lat": pts[-1][1], "lon": pts[-1][2]},
        }
        if hw in self.cov:
            c = self.cov[hw]
            c["ways"] += 1
            c["m"] += length
            for g, f in GROUPS.items():
                if f(tags):
                    c["groups"][g]["ways"] += 1
                    c["groups"][g]["m"] += length


def lane_list(tags):
    """Lane values in travel direction, or None if there is no turn:lanes tag."""
    for k in ("turn:lanes:forward", "turn:lanes"):
        if k in tags:
            return tags[k].split("|")
    return None


def turn_only_count(lanes):
    n = 0
    for v in lanes:
        toks = [t for t in v.split(";") if t]
        if toks and all(t in TURN_ONLY for t in toks):
            n += 1
    return n


def through_lanes(lanes):
    return sum(1 for v in lanes if v == "" or "through" in v.split(";") or "none" in v.split(";"))


def int_lanes(tags):
    try:
        return int(tags["lanes"])
    except (KeyError, ValueError):
        return None


def total_lanes(tags):
    """Total lanes in travel direction: lanes tag, else turn:lanes list length."""
    n = int_lanes(tags)
    if n is not None:
        return n
    lanes = lane_list(tags)
    return len(lanes) if lanes is not None else None


def through_count(rec):
    lanes = lane_list(rec["tags"])
    if lanes is not None:
        return through_lanes(lanes)
    if rec["tags"].get("oneway") in ("yes", "-1") and int_lanes(rec["tags"]) is not None:
        return int_lanes(rec["tags"])
    return None


def same_road(a, b):
    ta, tb = a["tags"], b["tags"]
    if ta.get("name") and ta.get("name") == tb.get("name"):
        return True
    if ta.get("ref") and ta.get("ref") == tb.get("ref"):
        return True
    return False


def corridor_label(rec):
    refs = {r.strip() for r in rec["tags"].get("ref", "").split(";")}
    for r in sorted(refs & CORRIDOR_REFS):
        return "ref:" + r
    name = rec["tags"].get("name", "")
    for token in CORRIDOR_NAMES:
        if token.lower() in name.lower():
            return "name:" + token
    return None


def find_candidates(ways):
    ends_at = defaultdict(list)
    starts_at = defaultdict(list)
    for wid, rec in ways.items():
        ends_at[rec["last"]["node"]].append(wid)
        starts_at[rec["first"]["node"]].append(wid)
    cands = []
    for wid, W in ways.items():
        if W["highway"] not in CLASSES:
            continue
        node = W["first"]["node"]
        preds = [p for p in ends_at.get(node, []) if p != wid
                 and ways[p]["highway"] in CLASSES and same_road(ways[p], W)]
        if len(preds) != 1:
            continue
        P = ways[preds[0]]
        wl = lane_list(W["tags"])
        verdict = None
        drop = None
        tp, tw = through_count(P), through_count(W)
        if wl is not None:
            tot_w, tot_p = total_lanes(W["tags"]), total_lanes(P["tags"])
            if (turn_only_count(wl) > 0 and tp is not None and tw is not None and tp > tw and tp >= 1
                    and tot_w is not None and tot_p is not None and tot_w <= tot_p):
                verdict = "tagged"
                drop = tp - tw
        else:
            lw, lp = int_lanes(W["tags"]), int_lanes(P["tags"])
            if (W["tags"].get("oneway") in ("yes", "-1") and P["tags"].get("oneway") in ("yes", "-1")
                    and lw is not None and lp is not None and lp > lw):
                verdict = "inferable"
                drop = lp - lw
                tp, tw = lp, lw
        if verdict is None:
            continue
        deg = len(ends_at.get(node, [])) + len(starts_at.get(node, []))
        cands.append({
            "verdict": verdict,
            "lane_drop": drop,
            "through_prev": tp,
            "through_here": tw,
            "turn_only_lanes_here": turn_only_count(wl) if wl is not None else None,
            "way_prev": P["id"],
            "way_here": wid,
            "transition_node": {"id": node, "lat": W["first"]["lat"], "lon": W["first"]["lon"],
                                "in_bbox": in_box(W["first"]["lat"], W["first"]["lon"])},
            "name": W["tags"].get("name") or P["tags"].get("name"),
            "ref": W["tags"].get("ref") or P["tags"].get("ref"),
            "highway_prev": P["highway"],
            "highway_here": W["highway"],
            "tags_prev": P["tags"],
            "tags_here": W["tags"],
            "node_degree_highway_ways": deg,
            "corridor": corridor_label(W) or corridor_label(P),
            "osm_links": ["https://www.openstreetmap.org/way/%d" % P["id"],
                          "https://www.openstreetmap.org/way/%d" % wid],
        })
    rank = lambda c: (c["verdict"] != "tagged", c["corridor"] is None, -c["lane_drop"],
                      c["way_here"], c["way_prev"])
    cands.sort(key=rank)
    reserve = [c for c in cands if c["corridor"]][:4]
    chosen = reserve + [c for c in cands if c not in reserve][:10 - len(reserve)]
    chosen.sort(key=rank)
    return cands, chosen


def main():
    pbf, out_path = sys.argv[1], sys.argv[2]
    h = Scan()
    h.apply_file(pbf, locations=True)

    coverage = {}
    for c in CLASSES:
        d = h.cov[c]
        row = {"ways": d["ways"], "km": round(d["m"] / 1000, 3), "groups": {}}
        for g in GROUPS:
            gm = d["groups"][g]["m"]
            row["groups"][g] = {
                "ways": d["groups"][g]["ways"],
                "km": round(gm / 1000, 3),
                "share_pct": round(100 * gm / d["m"], 2) if d["m"] else None,
            }
        coverage[c] = row

    cands, chosen = find_candidates(h.ways)
    out = {
        "script": "scripts/stage0/lb-001/scan.py",
        "pbf": pbf,
        "bbox_min_lon_min_lat_max_lon_max_lat": BBOX,
        "inside_rule": "way counts if any node lies in bbox; whole-way length, no clipping",
        "highway_ways_in_file": h.n_hw_all,
        "highway_ways_inside_bbox": len(h.ways),
        "ways_skipped_missing_node_location": h.n_no_loc,
        "coverage": coverage,
        "candidates_total": len(cands),
        "candidates_tagged_total": sum(1 for c in cands if c["verdict"] == "tagged"),
        "candidates_inferable_total": sum(1 for c in cands if c["verdict"] == "inferable"),
        "candidates_by_corridor": {},
        "selected_10": chosen,
        "all_candidates": cands,
    }
    for c in cands:
        if c["corridor"]:
            out["candidates_by_corridor"][c["corridor"]] = out["candidates_by_corridor"].get(c["corridor"], 0) + 1
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "w") as f:
        json.dump(out, f, indent=2, sort_keys=True)

    print("highway ways in file:", h.n_hw_all, "| inside bbox:", len(h.ways))
    print("\nclass | ways | km | " + " | ".join(f"{g} km (share %)" for g in GROUPS))
    for c in CLASSES:
        r = coverage[c]
        cells = [f"{r['groups'][g]['km']} ({r['groups'][g]['share_pct']})" for g in GROUPS]
        print(f"{c} | {r['ways']} | {r['km']} | " + " | ".join(cells))
    print("\ncandidates total:", len(cands), "tagged:", out["candidates_tagged_total"],
          "inferable:", out["candidates_inferable_total"])
    print("by corridor:", out["candidates_by_corridor"])
    for i, c in enumerate(chosen, 1):
        print(f"{i}. {c['verdict']} drop={c['lane_drop']} name={c['name']} ref={c['ref']} "
              f"prev={c['way_prev']} here={c['way_here']} node={c['transition_node']['id']} "
              f"({c['transition_node']['lat']:.6f},{c['transition_node']['lon']:.6f})")


if __name__ == "__main__":
    main()
