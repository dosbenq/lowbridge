"""Build the US coverage shape used by publish_basemap.sh (WW-1).

Input: Natural Earth 10m admin-0 countries (public domain), the "United States of America" feature.
Output (GeoJSON, lon in -180..180, polygons split at the antimeridian by the source):
  us-region.geojson    the polygon `pmtiles extract --region` cuts (50 states + DC), padded 0.05 deg so border tiles are whole
  us-coverage.geojson  a coarser copy (simplified 0.05 deg) that goes into world.json, read by the app for "inside the US"
Run: uv run --with shapely scripts/ww/make_us_region.py <ne_countries.geojson> <out_dir>
"""
import json, sys
from shapely.geometry import shape, mapping, MultiPolygon, box
from shapely.ops import unary_union

import os
src, out = sys.argv[1], sys.argv[2]
# NAV-8: TERRITORIES=1 adds Puerto Rico and the US Virgin Islands (Natural Earth lists them as their own admin-0 features). Guam, the
# Northern Marianas and American Samoa stay out: see docs/data-refresh.md.
INCLUDE = ("Puerto Rico", "United States Virgin Islands") if os.environ.get("TERRITORIES") == "1" else ()
feats = json.load(open(src))["features"]
us = [f for f in feats if f["properties"].get("ADMIN") == "United States of America"]
assert len(us) == 1, len(us)
geom = shape(us[0]["geometry"])
polys = list(geom.geoms) if isinstance(geom, MultiPolygon) else [geom]
# Keep the 50 states: drop small far-off islands (Guam-like pieces are separate features in NE; keep what is in the box below).
keep = [p for p in polys if box(-180, 17, 180, 72).contains(p.representative_point())]
for f in feats:
    if f["properties"].get("ADMIN") in INCLUDE:
        g = shape(f["geometry"])
        keep += list(g.geoms) if isinstance(g, MultiPolygon) else [g]
us50 = unary_union(keep)

def write(name, g):
    ps = list(g.geoms) if isinstance(g, MultiPolygon) else [g]
    fc = {"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {"name": name}, "geometry": mapping(MultiPolygon(ps))}]}
    json.dump(fc, open(f"{out}/{name}.geojson", "w"), separators=(",", ":"))
    pts = sum(len(p.exterior.coords) for p in ps)
    print(name, len(ps), "polygons", pts, "points", "bounds", [round(x, 2) for x in g.bounds])

# Clip padding at the antimeridian so no coordinate leaves -180..180.
region = us50.buffer(0.05).simplify(0.005).intersection(box(-180, -90, 180, 90))
coverage = us50.buffer(0.05).simplify(0.05).intersection(box(-180, -90, 180, 90))
write("us-region", region)
write("us-coverage", coverage)
