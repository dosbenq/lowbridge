"""LB-062 OSM survey: read the original tags of stop-category and brand POIs straight from the PBF.
Run: uv run --with osmium python -I scripts/m7/lb-062/survey.py data/osm/north-carolina-latest.osm.pbf data/lb062/survey.json
Writes every matching element (type, id, centre lat/lon, tags) so expected query results can be decided
from OSM before any search code runs. Way centre = middle node, as in scripts/build_search_index.py."""
import sys, json, osmium
src, out = sys.argv[1], sys.argv[2]
AMEN = {"fuel", "cafe", "pharmacy", "charging_station", "fast_food", "restaurant", "toilets", "atm", "bank", "hospital", "parking"}  # parking: I-168
TOURISM = {"hotel", "motel", "guest_house"}   # I-168
SHOP = {"coffee", "chemist", "convenience", "supermarket"}
BRANDS = ("starbucks", "sheetz", "walgreens", "bojangles")
rows = []
class H(osmium.SimpleHandler):
    def handle(self, o, ot, lat, lon):
        t = o.tags
        a, s, tr = t.get("amenity"), t.get("shop"), t.get("tourism")
        txt = " ".join((t.get("name", ""), t.get("brand", ""), t.get("operator", ""))).lower()
        if a in AMEN or s in SHOP or tr in TOURISM or any(b in txt for b in BRANDS):
            rows.append({"osm": f"{ot}{o.id}", "lat": lat, "lon": lon, "tags": {k: v for k, v in t}})
    def node(self, n):
        if n.tags and n.location.valid(): self.handle(n, "n", n.location.lat, n.location.lon)
    def way(self, w):
        if not w.tags: return
        try: loc = w.nodes[len(w.nodes) // 2].location
        except Exception: return
        if loc.valid(): self.handle(w, "w", loc.lat, loc.lon)
H().apply_file(src, locations=True, idx="flex_mem")
json.dump(rows, open(out, "w"))
print(len(rows), "elements")
