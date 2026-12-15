"""LB-074: builds three self-made low-poly Durham landmark models (GLB) from OpenStreetMap outlines plus simple detail.

    uv run scripts/lb074/make_landmarks.py extract   # once: pull the outlines from the NC extract into outlines.json
    uv run scripts/lb074/make_landmarks.py build     # write the GLBs and the manifest into the app bundle

Footprints are OpenStreetMap data (© OpenStreetMap contributors, ODbL 1.0), so every model is credited to OSM; the
extra detail (towers, roofs, legs, light poles) is drawn here. Heights that OSM does not carry are estimates and are
listed in the manifest. No third-party model files are used.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from geometry import Mesh, clean, to_local, write_glb  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
OUTLINES = Path(__file__).parent / "outlines.json"
ASSETS = ROOT / "app/Lowbridge/Lowbridge/MapAssets/landmarks"
PBF = ROOT / "data/osm/north-carolina-latest.osm.pbf"

# OSM ways used (all closed ways).
WAYS = {
    626679838: "Duke Chapel",
    27473106: "Durham Bulls Athletic Park grandstand",
    57377599: "Durham Bulls Athletic Park field",
    117148486: "Lucky Strike Water Tower",
    404419309: "Lucky Strike Smokestack",
}

ATTRIBUTION = "© OpenStreetMap contributors (ODbL 1.0); model self-made by Lowbridge (scripts/lb074/make_landmarks.py)"


def rgb(h: str) -> tuple[float, float, float]:
    return tuple(int(h[i:i + 2], 16) / 255 for i in (1, 3, 5))


STONE, STONE_DARK, SLATE = rgb("#b9a27c"), rgb("#9c8865"), rgb("#5d6169")
CONCRETE, ROOF, GRASS, STEEL = rgb("#c9c6bf"), rgb("#4b5563"), rgb("#4f8a3c"), rgb("#9aa3ad")
BRICK, WHITE, RED = rgb("#9a4b32"), rgb("#eeeeea"), rgb("#c8102e")


def extract(pbf: Path) -> None:
    """One pass over the state extract (about 15 min); keeps only the ways above, coordinates to 7 decimals."""
    import osmium

    found: dict[str, dict] = {}

    class H(osmium.SimpleHandler):
        def way(self, w):
            if w.id in WAYS:
                found[str(w.id)] = {"name": WAYS[w.id], "tags": dict(w.tags),
                                    "lonlat": [[round(n.lon, 7), round(n.lat, 7)] for n in w.nodes]}

    H().apply_file(str(pbf), locations=True, idx="flex_mem")
    missing = set(map(str, WAYS)) - set(found)
    if missing:
        raise SystemExit(f"ways not found: {sorted(missing)}")
    OUTLINES.write_text(json.dumps({"source": "OpenStreetMap, Geofabrik north-carolina-latest extract",
                                     "licence": "ODbL 1.0, © OpenStreetMap contributors", "ways": found}, indent=1) + "\n")
    print(f"wrote {OUTLINES.relative_to(ROOT)}")


def local(way: dict, lon0: float, lat0: float) -> list[tuple[float, float]]:
    return clean([to_local(lon, lat, lon0, lat0) for lon, lat in way["lonlat"]])


def centroid(poly) -> tuple[float, float]:
    a = np.array(poly)
    return float(a[:, 0].mean()), float(a[:, 1].mean())


def axis(poly) -> tuple[np.ndarray, np.ndarray]:
    """Unit vectors along and across the footprint's long axis (principal component of the outline points)."""
    a = np.array(poly) - np.array(poly).mean(axis=0)
    w, v = np.linalg.eigh(a.T @ a)
    u = v[:, np.argmax(w)]
    return u, np.array([-u[1], u[0]])


def chapel(ways: dict) -> tuple[Mesh, dict]:
    w = ways["626679838"]
    lon0 = float(np.mean([p[0] for p in w["lonlat"][:-1]]))
    lat0 = float(np.mean([p[1] for p in w["lonlat"][:-1]]))
    poly = local(w, lon0, lat0)
    m = Mesh()
    walls = 18.0  # estimate: nave walls up to the parapet
    m.prism(poly, 0, walls, STONE, roof_color=SLATE)
    u, v = axis(poly)
    pts = np.array(poly)
    along, across = pts @ u, pts @ v
    # Nave roof: a gabled ridge over the long axis, inset from the walls.
    lo, hi = along.min() + 4, along.max() - 4
    half = 0.38 * (np.percentile(across, 90) - np.percentile(across, 10)) / 2
    c0 = (across.max() + across.min()) / 2
    ridge = [lo * u + (c0 - half) * v, hi * u + (c0 - half) * v, hi * u + (c0 + half) * v, lo * u + (c0 + half) * v]
    m.prism([tuple(p) for p in ridge], walls, walls + 0.5, STONE, roof_color=SLATE, roof="gabled", roof_height=7)
    # Crossing tower where the transepts make the outline widest. Duke publishes the tower as 210 ft (64 m).
    bins = np.linspace(along.min(), along.max(), 24)
    widths = [np.ptp(across[(along >= a) & (along < b)]) if ((along >= a) & (along < b)).sum() > 1 else 0
              for a, b in zip(bins, bins[1:])]
    k = int(np.argmax(widths))
    t = (bins[k] + bins[k + 1]) / 2 * u + c0 * v
    angle = math.degrees(math.atan2(u[1], u[0]))
    side, top = 13.0, 52.0
    m.box(t[0], t[1], side, side, 0, top, STONE, roof_color=STONE_DARK, angle=angle)
    m.box(t[0], t[1], side - 3, side - 3, top, 58, STONE, roof_color=STONE_DARK, angle=angle)  # belfry stage
    for sx in (-1, 1):  # corner pinnacles to the published 64 m
        for sy in (-1, 1):
            p = t + sx * (side / 2 - 0.9) * u + sy * (side / 2 - 0.9) * v
            m.box(p[0], p[1], 1.8, 1.8, top, 60, STONE, angle=angle, roof="pyramidal", roof_height=4.6)
    m.box(t[0], t[1], side - 3, side - 3, 58, 58.3, STONE_DARK, angle=angle, roof="pyramidal", roof_height=3)
    return m, {"lat": lat0, "lon": lon0, "heights": "tower 64 m (Duke University, 210 ft); walls 18 m and roof 25.5 m estimated"}


def ballpark(ways: dict) -> tuple[Mesh, dict]:
    field, stand = ways["57377599"], ways["27473106"]
    lon0 = float(np.mean([p[0] for p in field["lonlat"][:-1]]))
    lat0 = float(np.mean([p[1] for p in field["lonlat"][:-1]]))
    m = Mesh()
    m.prism(local(field, lon0, lat0), 0, 0.4, GRASS)
    sp = local(stand, lon0, lat0)
    m.prism(sp, 0, 14, CONCRETE, roof_color=ROOF)  # estimate: grandstand roofline about 14 m
    # Six light towers spread along the grandstand outline, 35 m (estimate).
    pts = np.array(sp)
    seg = np.r_[0, np.cumsum(np.linalg.norm(np.diff(np.vstack([pts, pts[:1]]), axis=0), axis=1))]
    fc = np.array(centroid(local(field, lon0, lat0)))
    for f in np.linspace(0, seg[-1], 7)[:-1]:
        i = int(np.searchsorted(seg, f, side="right") - 1) % len(pts)
        p = pts[i]
        if np.linalg.norm(p - fc) < 60:  # only the outer edge of the stand
            continue
        m.box(p[0], p[1], 1.2, 1.2, 14, 35, STEEL)
        m.box(p[0], p[1], 6, 1.5, 33, 36.5, WHITE, angle=math.degrees(math.atan2(*(fc - p)[::-1])) + 90)
    return m, {"lat": lat0, "lon": lon0, "heights": "grandstand 14 m and light towers 35 m estimated"}


def lucky_strike(ways: dict) -> tuple[Mesh, dict]:
    tower, stack = ways["117148486"], ways["404419309"]
    lon0 = float(np.mean([p[0] for p in tower["lonlat"][:-1]]))
    lat0 = float(np.mean([p[1] for p in tower["lonlat"][:-1]]))
    m = Mesh()
    legs = local(tower, lon0, lat0)
    leg_top, tank_r = 30.0, 6.0  # estimates
    for x, y in legs:  # four legs leaning in to the tank
        m.cylinder(x, y, 0.6, 0, leg_top, STEEL, sides=6)
        mx, my = x * 0.35, y * 0.35
        m.quad((x, y, 0.5), (mx, my, leg_top), (mx + 0.4, my + 0.4, leg_top), (x + 0.4, y + 0.4, 0.5), STEEL)
    m.cylinder(0, 0, tank_r, leg_top, leg_top + 3, WHITE, sides=16)
    m.cylinder(0, 0, tank_r, leg_top + 3, leg_top + 5, RED, sides=16)  # the red Lucky Strike roundel band
    m.cylinder(0, 0, tank_r, leg_top + 5, leg_top + 8, WHITE, sides=16, roof="cone", roof_height=4)
    sp = local(stack, lon0, lat0)
    cx, cy = centroid(sp)
    r = max(math.dist((cx, cy), p) for p in sp)
    h = float(stack["tags"].get("height", 33))  # tagged in OSM
    m.cylinder(cx, cy, r, 0, h - 6, BRICK, sides=14, r_top=r * 0.82)
    m.cylinder(cx, cy, r * 0.82, h - 6, h - 2, WHITE, sides=14, r_top=r * 0.8)  # lettering band
    m.cylinder(cx, cy, r * 0.8, h - 2, h, BRICK, sides=14, r_top=r * 0.8)
    return m, {"lat": lat0, "lon": lon0, "heights": f"smokestack {h:.0f} m (OSM height tag); water tower 42 m estimated"}


LANDMARKS = [
    ("duke_chapel", "Duke Chapel", chapel, [626679838]),
    ("durham_bulls_athletic_park", "Durham Bulls Athletic Park", ballpark, [57377599, 27473106]),
    ("lucky_strike_tower", "Lucky Strike water tower and smokestack", lucky_strike, [117148486, 404419309]),
]


def build(out: Path) -> list[dict]:
    ways = json.loads(OUTLINES.read_text())["ways"]
    out.mkdir(parents=True, exist_ok=True)
    manifest = []
    for ident, name, make, ids in LANDMARKS:
        mesh, info = make(ways)
        size = write_glb(mesh, out / f"{ident}.glb", name, extras={"attribution": ATTRIBUTION})
        manifest.append({"id": ident, "name": name, "lat": round(info["lat"], 7), "lon": round(info["lon"], 7),
                         "file": f"{ident}.glb", "triangles": mesh.triangles, "bytes": size,
                         "osm": [f"way/{i}" for i in ids], "heights": info["heights"],
                         "licence": "ODbL 1.0 (footprints © OpenStreetMap contributors); self-made geometry",
                         "attribution": ATTRIBUTION})
        print(f"{ident}: {mesh.triangles} triangles, {size / 1024:.1f} KB")
    (out / "landmarks.json").write_text(json.dumps(manifest, indent=1) + "\n")
    return manifest


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("step", choices=["extract", "build"])
    ap.add_argument("--pbf", type=Path, default=PBF)
    ap.add_argument("--out", type=Path, default=ASSETS)
    a = ap.parse_args()
    extract(a.pbf) if a.step == "extract" else build(a.out)


if __name__ == "__main__":
    main()
