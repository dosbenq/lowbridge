"""Build the on-device search index (docs/interfaces/search.md) from an OSM PBF.
Run: uv run --with osmium python -I scripts/build_search_index.py IN.pbf OUT.search.sqlite [region]
Derived from scripts/stage0/lb-006/build_fts.py; adds the contract schema (kind, context, rank, osm ids).
"""
import sys, os, re, math, sqlite3, time, collections, datetime, types, unicodedata
import osmium
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # python -I leaves the script folder off the path
from nearest_place import nearest_place, scell
from osm_relations import relations

src, out = sys.argv[1], sys.argv[2]
region = sys.argv[3] if len(sys.argv) > 3 else os.path.basename(src).split("-latest")[0].split(".")[0]
if os.path.exists(out): os.remove(out)

PLACE_RANK = {"city": 90, "town": 70, "suburb": 50, "village": 50, "neighbourhood": 35, "quarter": 35,
              "hamlet": 30, "locality": 15, "island": 20, "square": 15}
HIGHWAY_RANK = {"motorway": 55, "trunk": 55, "primary": 50, "secondary": 45, "tertiary": 40, "residential": 30,
                "unclassified": 30, "living_street": 25}
POI = ("amenity", "shop", "tourism", "leisure", "office", "healthcare", "craft")
POI_RANK = {"amenity": 30, "tourism": 35, "healthcare": 30, "shop": 25, "leisure": 25, "office": 20, "craft": 15}
# Features that are places to drive to without any key above: (key, values) -> rank.
OTHER_POI = {("aeroway", "aerodrome"): 40, ("boundary", "national_park"): 40}
NOTABLE_RANK = 55     # a place with its own Wikidata or Wikipedia entry: above the other places that share its words

# LB-062: stop categories and brands. Unnamed POIs of these kinds are still useful stops, so they get a
# fallback name (brand, then operator, then this label). Raw tags go to the poi_tag side table.
# I-168 adds atm ("ATM") and parking ("Parking"); unnamed parking that is not open to the public (access private,
# no, customers, permit or delivery) gets no fallback name, so it is not indexed.
FALLBACK_NAME = {"fuel": "Gas station", "charging_station": "EV charging station", "toilets": "Restroom", "atm": "ATM",
                 "parking": "Parking"}
NOT_PUBLIC = ("private", "no", "customers", "permit", "delivery")
TAG_KEYS = ("amenity", "shop", "cuisine", "brand", "brand:wikidata", "tourism")
def feature(t):
    """(detail, rank) for tags that make a place, or None."""
    found = next(((f"{k}={t[k]}", POI_RANK[k]) for k in POI if k in t), None)
    found = found or next(((f"{k}={v}", r) for (k, v), r in OTHER_POI.items() if t.get(k) == v), None)
    if found and ("wikidata" in t or "wikipedia" in t):
        return found[0], max(found[1], NOTABLE_RANK)
    return found
def relation_wanted(t):   # a named place; boundaries of towns and roads drawn as relations are not places here
    return "name" in t and "place" not in t and "highway" not in t and feature(t) is not None
def words(s): return re.findall(r"[^\W_]+", unicodedata.normalize("NFKD", s.casefold()).encode("ascii", "ignore").decode())

addr_rows, place_rows, poi_rows, streets = [], [], [], []   # tuples; context filled after parse
grid = collections.defaultdict(collections.Counter)         # 0.01 deg cell -> Counter of "City 27701"
cell = lambda lat, lon: (round(lat / 0.01), round(lon / 0.01))
# Named settlements for the nearest-place fallback (LB-128); 0.05 deg cells (~5 km).
SETTLEMENTS = ("city", "town", "village", "suburb", "hamlet")
settle = collections.defaultdict(list)                      # cell -> [(name, lat, lon)]

class H(osmium.SimpleHandler):
    def handle(self, o, ot, lat, lon):
        t = o.tags
        hn, st = t.get("addr:housenumber"), t.get("addr:street")
        ctx = f"{t.get('addr:city', '')} {t.get('addr:postcode', '')}".strip()
        if hn and st:
            if ctx: grid[cell(lat, lon)][ctx] += 1
            addr_rows.append((0, f"{hn} {st}", ctx, "", lat, lon, 10, ot, o.id, None))
        nm = t.get("name")
        if not nm and any(k in t for k in POI):   # unnamed stop: brand, operator or a category label (LB-062)
            nm = t.get("brand") or t.get("operator")
            if not nm and not (t.get("amenity") == "parking" and t.get("access") in NOT_PUBLIC):
                nm = FALLBACK_NAME.get(t.get("amenity", ""))
        if not nm: return
        if "place" in t:
            pop = t.get("population", "")
            rank = PLACE_RANK.get(t["place"], 10) + (5 if pop.isdigit() and int(pop) > 100000 else 0)
            place_rows.append((2, nm, "", t["place"], lat, lon, min(rank, 100), ot, o.id, None))
            if t["place"] in SETTLEMENTS: settle[scell(lat, lon)].append((nm, lat, lon))
        elif "highway" in t and not hn:
            streets.append((1, nm, ctx, t["highway"], lat, lon, HIGHWAY_RANK.get(t["highway"], 15), ot, o.id, None))
        elif found := feature(t):
            tags = tuple(t.get(x, "") for x in TAG_KEYS)
            poi_rows.append((3, nm, ctx, found[0], lat, lon, found[1], ot, o.id, tags if any(tags) else None))
    def node(self, n):
        if n.tags and n.location.valid(): self.handle(n, "n", n.location.lat, n.location.lon)
    def way(self, w):
        if not w.tags: return
        try: loc = w.nodes[len(w.nodes) // 2].location
        except Exception: return
        if loc.valid(): self.handle(w, "w", loc.lat, loc.lon)

# The same ground under different tags: a park's relation and its label node are often tagged differently.
GREEN = ("leisure=park", "leisure=nature_reserve", "boundary=national_park")
SAME_PLACE_M = 500

def list_once(rows, extents):
    """A relation is often the grounds around a building, or the outline of a place that also has a label node. When a node or way
    of the same name and kind of thing lies inside the relation or within SAME_PLACE_M of its point, that row stays (its id and
    point, as before relations were read) with the higher rank of the two, and the relation is not listed."""
    key = lambda r: (r[1].casefold(), "green" if r[3] in GREEN else r[3])
    metres = lambda a, b: 111320 * math.hypot(a[4] - b[4], (a[5] - b[5]) * math.cos(math.radians(a[4])))
    listed, dropped = collections.defaultdict(list), set()
    for i, r in enumerate(rows):
        if r[7] != "r": listed[key(r)].append(i)
    for i, r in enumerate(rows):
        if r[7] != "r": continue
        s, w, n, e = extents.get(r[8], (r[4], r[5], r[4], r[5]))
        same = listed[key(r)]
        there = [j for j in same if (s <= rows[j][4] <= n and w <= rows[j][5] <= e) or metres(r, rows[j]) < SAME_PLACE_M]
        if not there:
            same.append(i)      # a later relation of the same place is measured against this one
            continue
        j = min(there, key=lambda j: metres(r, rows[j]))
        k = rows[j]
        tags = tuple(a or b for a, b in zip(k[9], r[9])) if k[9] and r[9] else k[9] or r[9]
        rows[j] = k[:6] + (max(k[6], r[6]),) + k[7:9] + (tags,)
        dropped.add(i)
    return [r for i, r in enumerate(rows) if i not in dropped]

t0 = time.time()
handler = H()
handler.apply_file(src, locations=True, idx="flex_mem")
extents = {}
mapped = relations(src, relation_wanted, extents)
for rid, tags, lat, lon in mapped:
    handler.handle(types.SimpleNamespace(tags=tags, id=rid), "r", lat, lon)
before = len(addr_rows) + len(poi_rows)
addr_rows, poi_rows = list_once(addr_rows, extents), list_once(poi_rows, extents)
print(f"relations={len(mapped)} listed_already={before - len(addr_rows) - len(poi_rows)}")
print(f"parsed in {time.time()-t0:.0f}s: addr={len(addr_rows)} street_ways={len(streets)} place={len(place_rows)} poi={len(poi_rows)}")

def fill(row):  # fill an empty context from the most common address context nearby, else the nearest place name
    if row[2]: return row
    cy, cx = cell(row[4], row[5]); c = collections.Counter()
    for dy in (0, -1, 1):
        for dx in (0, -1, 1): c.update(grid.get((cy + dy, cx + dx), {}))
        if c: break
    return row[:2] + (c.most_common(1)[0][0] if c else nearest_place(settle, row[4], row[5]),) + row[3:]

seen, rows = set(), addr_rows + place_rows
for r in poi_rows: rows.append(fill(r))
for r in map(fill, streets):                     # one street row per (name, locality)
    k = (r[1], r[2] or (round(r[4] / 0.05), round(r[5] / 0.05)))
    if k not in seen: seen.add(k); rows.append(r)
for i, r in enumerate(rows):
    if r[0] == 0 and not r[2]: rows[i] = fill(r)

db = sqlite3.connect(out)
db.executescript("""
PRAGMA page_size=4096;
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL,
  detail TEXT NOT NULL, lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL,
  osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL);
-- search.md v1.1 (LB-062): raw OSM tags of POIs, keyed by place.id (v1.2 adds tourism); readers must treat a missing table as "no tags"
CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL,
  brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL,
  tourism TEXT NOT NULL);   -- v1.2 (I-168): hotel, motel, guest_house, ...""")
db.executemany("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?)",
               ((i, k, n, c, d, round(la * 1e7), round(lo * 1e7), rk, ot, oid)
                for i, (k, n, c, d, la, lo, rk, ot, oid, _) in enumerate(rows, 1)))
db.executemany("INSERT INTO poi_tag VALUES(?,?,?,?,?,?,?)", ((i, *r[9]) for i, r in enumerate(rows, 1) if r[9]))
db.execute("CREATE INDEX poi_tag_amenity ON poi_tag(amenity)")
db.execute("CREATE INDEX poi_tag_shop ON poi_tag(shop)")
db.execute("CREATE INDEX poi_tag_tourism ON poi_tag(tourism)")
# Brand words that the name does not already contain (name "Family Fare", brand "Shell"); contentless, rowid = place.id.
db.execute("CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3')")
db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)",
               ((i, r[9][3]) for i, r in enumerate(rows, 1) if r[9] and r[9][3] and not set(words(r[9][3])) <= set(words(r[1]))))
db.execute("""CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
  tokenize='unicode61 remove_diacritics 2', prefix='2 3')""")
db.execute("INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place")
ts = osmium.io.Reader(src).header().get("osmosis_replication_timestamp") or ""
db.executemany("INSERT INTO meta VALUES(?,?)", [("format", "lowbridge-search"), ("version", "1"), ("version_minor", "2"), ("region", region),
    ("osm_timestamp", ts), ("built_at", datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))])
db.commit(); db.execute("INSERT INTO place_fts(place_fts) VALUES('optimize')"); db.execute("INSERT INTO brand_fts(brand_fts) VALUES('optimize')")
db.commit()
print("poi_tag rows", db.execute("SELECT count(*) FROM poi_tag").fetchone()[0], "brand_fts rows", db.execute("SELECT count(*) FROM brand_fts_docsize").fetchone()[0])
db.execute("VACUUM"); db.close()
print(f"rows={len(rows)} sqlite_MB={os.path.getsize(out)/1e6:.1f} total {time.time()-t0:.0f}s")
