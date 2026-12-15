"""LB-066: debug render of lane corridors over raw OSM ways, plus a numeric alignment check.

Usage (from repo root):
  uv run python -I scripts/m8/lb066_render.py <lowbridge-route> <graph> <osm.pbf> <out_dir> [--png-dir results/m8/LB-066]

Routes each case with options.lane_corridors, reads the highway ways around the junctions straight from the OSM extract
(not from the graph, so the check is not circular), draws both, and writes <out_dir>/metrics.json:
  centre_err_m  for each OSM vertex of the corridor's approach ways inside the drawn approach, how far the way is from
                where OSM puts it: half the difference of its distances to the left and right edge lines on a one-way road
                (0 = lanes centred on the way); on a two-way road, how far the right edge is from half the way's total
                `lanes` (both directions) times the lane width (0 = way in the middle of the whole road).
"""
import json
import math
import subprocess
import sys
from pathlib import Path

import matplotlib
import numpy as np

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.path import Path as MPath  # noqa: E402

# name, origin, destination, instruction substring of the maneuver to draw. 1-6: the LB-029 junctions.
CASES = [
    ("1-fordham-right-cleland", (35.9218487, -79.0256231), (35.9207811, -79.0260157), "Cleland"),
    ("2-duke-right-stadium", (36.0234261, -78.9055145), (36.033452, -78.905486), "Stadium"),
    ("3-dartmouth-left-six-forks", (35.8389593, -78.6393653), (35.8380943, -78.641575), "Six Forks"),
    ("4-i40-exit-287", (35.834297, -78.769471), (35.8326145, -78.7662166), "exit 287"),
    ("5-apex-hwy-right-okelly", (35.8446752, -78.8897733), (35.845841, -78.887984), "O'Kelly"),
    ("6-eubanks-left-nc86", (35.9688015, -79.061476), (35.969203, -79.0611497), "NC-86"),
    ("7-i40-exit-287-1km", (35.8420, -78.7880), (35.8326145, -78.7662166), "exit 287"),
    ("8-nc147-exit-4a", (36.0045, -78.9195), (35.9917, -78.9046), "exit 4A"),
    ("9-i85-i40-fork", (36.085, -79.215), (36.02, -78.93), "Keep left for I-85"),
    ("10-i40-exit-270", (36.085, -79.215), (35.94, -79.0), "exit 270"),
    ("11-i85-exit-161-count-only", (36.085, -79.215), (36.02, -78.93), "exit 161"),
]
HIGHWAY = {"motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "service",
           "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link"}


def route_all(binary, graph, out):
    req, resp = out / "requests.jsonl", out / "responses.jsonl"
    req.write_text("".join(json.dumps({"origin": {"lat": o[0], "lon": o[1]}, "destination": {"lat": d[0], "lon": d[1]},
                                       "options": {"lane_corridors": True}}) + "\n" for _, o, d, _ in CASES))
    subprocess.run([binary, "batch", graph, str(req), str(resp)], check=True)
    return [json.loads(line) for line in resp.read_text().splitlines()]


def osm_ways(pbf, boxes, cache):
    if cache.exists():  # reused only if it covers every junction asked for
        c = json.loads(cache.read_text())
        if all(any(o[0] <= b[0] and o[1] <= b[1] and o[2] >= b[2] and o[3] >= b[3] for o in c["boxes"]) for b in boxes):
            return {int(k): v for k, v in c["ways"].items()}
    import osmium
    ways = {}
    for w in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations():
        if not w.is_way() or w.tags.get("highway") not in HIGHWAY:
            continue
        pts = [(n.lat, n.lon) for n in w.nodes if n.location.valid()]
        if any(b[0] <= la <= b[2] and b[1] <= lo <= b[3] for la, lo in pts for b in boxes):
            ways[w.id] = {"pts": pts, "tags": {k: w.tags.get(k) for k in ("highway", "oneway", "lanes", "turn:lanes", "name", "ref") if w.tags.get(k)}}
    cache.write_text(json.dumps({"boxes": boxes, "ways": ways}))
    return ways


class Local:
    def __init__(self, lat0, lon0):
        self.lat0, self.lon0, self.kx = lat0, lon0, 111320 * math.cos(math.radians(lat0))

    def xy(self, coords_lonlat):
        a = np.asarray(coords_lonlat, float).reshape(-1, 2)
        return np.c_[(a[:, 0] - self.lon0) * self.kx, (a[:, 1] - self.lat0) * 110574]


def dist_to_line(p, line):
    a, b = line[:-1], line[1:]
    ab = b - a
    t = np.clip(((p - a) * ab).sum(1) / np.maximum((ab * ab).sum(1), 1e-9), 0, 1)
    return float(np.min(np.hypot(*(a + ab * t[:, None] - p).T)))


def pick(route, needle):
    for c in route.get("lane_corridors", []):
        if needle in route["maneuvers"][c["maneuver_index"]]["instruction"]:
            return c
    return None


def render(name, route, cor, ways, png):
    m = route["maneuvers"][cor["maneuver_index"]]
    loc = Local(m["location"]["lat"], m["location"]["lon"])
    fig, axes = plt.subplots(1, 2, figsize=(10, 5.4), dpi=80)
    approach = [l for l in cor["lanes"] if l["branch"] == "approach"]
    edges = [loc.xy(k["line"]) for k in cor["markings"] if k["type"] == "edge"][:2]  # approach left, right
    errs = []
    polys = [MPath(loc.xy(l["polygon"])) for l in approach]
    for wid in cor["osm_way_ids"]:
        w = ways.get(wid)
        if not w:
            continue
        twoway = w["tags"].get("oneway") not in ("yes", "1", "-1") and w["tags"].get("highway") != "motorway" \
            and not w["tags"].get("highway", "").endswith("_link")
        for p in loc.xy([(lo, la) for la, lo in w["pts"]]):
            if not any(pp.contains_point(p, radius=4.0) or pp.contains_point(p, radius=-4.0) for pp in polys):  # LB-082: 4 m, a way up to a lane off the corridor still counts
                continue
            dl, dr = dist_to_line(p, edges[0]), dist_to_line(p, edges[1])
            if not twoway:
                errs.append(abs(dl - dr) / 2)
            elif str(w["tags"].get("lanes", "")).isdigit():  # the way is the middle of all its lanes, both directions
                errs.append(abs(dr - int(w["tags"]["lanes"]) * cor["lane_width_m"] / 2))
    centre = loc.xy(cor["gore"]["nose"])[0] / 2 if cor.get("gore") else np.zeros(2)  # zoom between junction and gore nose
    for ax, half in zip(axes, (None, 70)):
        ax.set_facecolor("#e9edf2")
        for w in ways.values():
            xy = loc.xy([(lo, la) for la, lo in w["pts"]])
            ax.plot(xy[:, 0], xy[:, 1], color="#b6bec9", lw=0.8, zorder=1)
        for l in cor["lanes"]:
            xy = loc.xy(l["polygon"])
            ax.fill(xy[:, 0], xy[:, 1], color="#2f6fde" if l["target"] else "#4b5563", alpha=0.85 if l["target"] else 0.9, lw=0, zorder=2)
        if cor.get("gore"):
            xy = loc.xy(cor["gore"]["polygon"])
            ax.fill(xy[:, 0], xy[:, 1], facecolor="none", edgecolor="white", hatch="////", lw=0, zorder=3)
        for k in cor["markings"]:
            xy = loc.xy(k["line"])
            ax.plot(xy[:, 0], xy[:, 1], color="#f5c518" if k["color"] == "yellow" else "white",
                    lw=1.2, ls=(0, (1, 3)) if k["style"] == "dashed" else "-", zorder=4)
        for a in cor["arrows"]:
            x, y = loc.xy(a["at"])[0]
            r = math.radians(a["bearing_deg"])
            ax.annotate("", xy=(x + 4 * math.sin(r), y + 4 * math.cos(r)), xytext=(x - 2 * math.sin(r), y - 2 * math.cos(r)),
                        arrowprops=dict(arrowstyle="-|>", color="#ffd166" if a["target"] else "#cbd5e1", lw=1.2), zorder=5)
        for wid in cor["osm_way_ids"]:
            if wid in ways:
                xy = loc.xy([(lo, la) for la, lo in ways[wid]["pts"]])
                ax.plot(xy[:, 0], xy[:, 1], color="#e0245e", lw=0.9, marker=".", ms=3, zorder=6)
        allxy = np.vstack([loc.xy(l["polygon"]) for l in cor["lanes"]])
        if half:
            ax.set_xlim(centre[0] - half, centre[0] + half); ax.set_ylim(centre[1] - half, centre[1] + half)
        else:
            lo_, hi_ = allxy.min(0) - 20, allxy.max(0) + 20
            c, r = (lo_ + hi_) / 2, max(hi_ - lo_) / 2
            ax.set_xlim(c[0] - r, c[0] + r); ax.set_ylim(c[1] - r, c[1] + r)
        ax.set_aspect("equal"); ax.tick_params(labelsize=7)
    axes[0].set_title(f"{m['instruction']} ({cor['kind']}, {cor['level']})", fontsize=9)
    axes[1].set_title("junction, 140 m square, metres; red = OSM ways", fontsize=9)
    fig.text(0.995, 0.005, "© OpenStreetMap contributors", ha="right", va="bottom", fontsize=6, color="#4b5563")
    fig.tight_layout(); fig.savefig(png); plt.close(fig)
    from PIL import Image
    Image.open(png).convert("RGB").quantize(64).save(png, optimize=True)  # small PNGs for results/
    e = np.array(errs) if errs else np.array([np.nan])
    return {"case": name, "instruction": m["instruction"], "kind": cor["kind"], "level": cor["level"], "approach_m": cor["approach_m"],
            "after_m": cor["after_m"], "lanes_at_junction": len(route["maneuvers"][cor["maneuver_index"]]["lane_guidance"]["lanes"])
            if m.get("lane_guidance") else None, "target_lanes": cor["target_lanes"], "gore": bool(cor.get("gore")),
            "arrows": len(cor["arrows"]), "osm_vertices_checked": len(errs),
            "centre_err_m_median": round(float(np.nanmedian(e)), 2), "centre_err_m_max": round(float(np.nanmax(e)), 2)}


def main():
    binary, graph, pbf, out = sys.argv[1:5]
    out = Path(out); out.mkdir(parents=True, exist_ok=True)
    png_dir = Path(sys.argv[sys.argv.index("--png-dir") + 1]) if "--png-dir" in sys.argv else out
    png_dir.mkdir(parents=True, exist_ok=True)
    resps = route_all(binary, graph, out)
    boxes = []
    for r in resps:
        for c in r["route"].get("lane_corridors", []):
            ll = np.array([p for l in c["lanes"] for p in l["polygon"]])
            boxes.append((ll[:, 1].min() - 0.003, ll[:, 0].min() - 0.003, ll[:, 1].max() + 0.003, ll[:, 0].max() + 0.003))
    ways = osm_ways(pbf, boxes, out / "osm_ways.json")
    rows = []
    for (name, _, _, needle), r in zip(CASES, resps):
        cor = pick(r["route"], needle)
        if cor is None:
            rows.append({"case": name, "error": "no corridor"}); print(name, "no corridor"); continue
        row = render(name, r["route"], cor, ways, png_dir / f"{name}.png")
        rows.append(row); print(json.dumps(row))
    (out / "metrics.json").write_text(json.dumps(rows, indent=1))


if __name__ == "__main__":
    main()
