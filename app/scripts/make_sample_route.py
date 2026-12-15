"""Sample route for the LB-021 style screenshots: downtown Durham to RDU airport via NC 147 (I-885) and I-40.

Fastest path on full OSM way geometry (not routing: a fixed demo line), written as GeoJSON with the route, the
I-40 ramp as the "upcoming maneuver" segment, its arrowhead, and start and end points.
  .venv/bin/python -I app/scripts/make_sample_route.py data/osm/north-carolina-latest.osm.pbf app/Lowbridge/Styles/sample-route.geojson
"""
import heapq
import json
import math
import sys

import osmium

BBOX = (-79.0, 35.84, -78.75, 36.03)
START, END = (35.9952, -78.9012), (35.8776, -78.7880)  # CCB Plaza, RDU terminal 2 approach
KMH = {"motorway": 105, "motorway_link": 60, "trunk": 90, "trunk_link": 50, "primary": 65, "primary_link": 45,
       "secondary": 60, "secondary_link": 40, "tertiary": 50, "tertiary_link": 35, "unclassified": 40,
       "residential": 30}


def dist(a, b):
    k = math.cos(math.radians(a[0]))
    return 111_195 * math.hypot(a[0] - b[0], (a[1] - b[1]) * k)


def main(pbf, out):
    coord, graph, info = {}, {}, {}
    fp = osmium.FileProcessor(pbf).with_locations().with_filter(osmium.filter.KeyFilter("highway"))
    for w in fp:
        if not w.is_way() or w.tags.get("highway") not in KMH or w.tags.get("access") in ("no", "private"):
            continue
        pts = [(n.ref, n.location.lat, n.location.lon) for n in w.nodes if n.location.valid()]
        if not any(BBOX[1] < la < BBOX[3] and BBOX[0] < lo < BBOX[2] for _, la, lo in pts):
            continue
        hw = w.tags["highway"]
        oneway = w.tags.get("oneway") == "yes" or hw == "motorway" or w.tags.get("junction") == "roundabout"
        for (a, la, lo), (b, lb, lob) in zip(pts, pts[1:]):
            coord[a], coord[b] = (la, lo), (lb, lob)
            t = dist((la, lo), (lb, lob)) / (KMH[hw] / 3.6)
            graph.setdefault(a, []).append((b, t))
            info[(a, b)] = (hw, w.tags.get("ref", ""))
            if not oneway:
                graph.setdefault(b, []).append((a, t))
                info[(b, a)] = info[(a, b)]
    near = lambda p: min(graph, key=lambda n: dist(coord[n], p))
    s, e = near(START), near(END)
    best, prev, heap = {s: 0.0}, {}, [(0.0, s)]
    while heap:
        d, u = heapq.heappop(heap)
        if u == e:
            break
        if d > best[u]:
            continue
        for v, t in graph.get(u, []):
            if d + t < best.get(v, math.inf):
                best[v], prev[v] = d + t, u
                heapq.heappush(heap, (d + t, v))
    path = [e]
    while path[-1] != s:
        path.append(prev[path[-1]])
    path.reverse()
    line = [coord[n] for n in path]
    seq = [info[(p, q)] for p, q in zip(path, path[1:])]
    print([k for i, k in enumerate(seq) if i == 0 or seq[i - 1] != k])
    # Upcoming maneuver: the ramp onto I-40 (seq[i] is the edge leaving path[i]).
    i40 = seq.index(("motorway", "I 40"))
    ramp = max(i for i in range(1, i40) if seq[i - 1][0] == "motorway" and seq[i][0] == "motorway_link")
    lo, hi = ramp, ramp
    while lo > 0 and dist(line[lo], line[ramp]) < 150:
        lo -= 1
    while hi < len(line) - 1 and dist(line[hi], line[ramp]) < 220:
        hi += 1
    a, b = line[hi - 1], line[hi]
    bearing = math.degrees(math.atan2((b[1] - a[1]) * math.cos(math.radians(a[0])), b[0] - a[0])) % 360
    ll = lambda pts: [[round(p[1], 6), round(p[0], 6)] for p in pts]
    feat = lambda role, geom, **p: {"type": "Feature", "properties": {"role": role, **p}, "geometry": geom}
    fc = {"type": "FeatureCollection", "features": [
        feat("route", {"type": "LineString", "coordinates": ll(line)}),
        feat("maneuver", {"type": "LineString", "coordinates": ll(line[lo:hi + 1])}),
        feat("arrow", {"type": "Point", "coordinates": ll([b])[0]}, bearing=round(bearing)),
        feat("start", {"type": "Point", "coordinates": ll([line[0]])[0]}),
        feat("end", {"type": "Point", "coordinates": ll([line[-1]])[0]}),
    ]}
    with open(out, "w") as f:
        json.dump(fc, f, separators=(",", ":"))
    km = sum(dist(p, q) for p, q in zip(line, line[1:])) / 1000
    print(f"{len(line)} points, {km:.1f} km, {best[e] / 60:.1f} min, ramp at {line[ramp]}")


if __name__ == "__main__":
    main(*sys.argv[1:])
