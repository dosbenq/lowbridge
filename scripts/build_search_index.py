"""Build the on-device search index (docs/interfaces/search.md) from an OSM PBF.
Run: uv run --with osmium python -I scripts/build_search_index.py IN.pbf OUT.search.sqlite [region]
Derived from scripts/stage0/lb-006/build_fts.py; adds the contract schema (kind, context, rank, osm ids).
"""
import sys, os, sqlite3, time, collections, datetime
import osmium

src, out = sys.argv[1], sys.argv[2]
region = sys.argv[3] if len(sys.argv) > 3 else os.path.basename(src).split("-latest")[0].split(".")[0]
if os.path.exists(out): os.remove(out)

PLACE_RANK = {"city": 90, "town": 70, "suburb": 50, "village": 50, "neighbourhood": 35, "quarter": 35,
              "hamlet": 30, "locality": 15, "island": 20, "square": 15}
HIGHWAY_RANK = {"motorway": 55, "trunk": 55, "primary": 50, "secondary": 45, "tertiary": 40, "residential": 30,
                "unclassified": 30, "living_street": 25}
POI = ("amenity", "shop", "tourism", "leisure", "office", "healthcare", "craft")
POI_RANK = {"amenity": 30, "tourism": 35, "healthcare": 30, "shop": 25, "leisure": 25, "office": 20, "craft": 15}

addr_rows, place_rows, poi_rows, streets = [], [], [], []   # tuples; context filled after parse
grid = collections.defaultdict(collections.Counter)         # 0.01 deg cell -> Counter of "City 27701"
cell = lambda lat, lon: (round(lat / 0.01), round(lon / 0.01))
# Named settlements for the nearest-place fallback (LB-128); 0.05 deg cells (~5 km).
SETTLEMENTS = ("city", "town", "village", "suburb", "hamlet")
settle = collections.defaultdict(list)                      # cell -> [(name, lat, lon)]
scell = lambda lat, lon: (round(lat / 0.05), round(lon / 0.05))

class H(osmium.SimpleHandler):
    def handle(self, o, ot, lat, lon):
        t = o.tags
        hn, st = t.get("addr:housenumber"), t.get("addr:street")
        ctx = f"{t.get('addr:city', '')} {t.get('addr:postcode', '')}".strip()
        if hn and st:
            if ctx: grid[cell(lat, lon)][ctx] += 1
            addr_rows.append((0, f"{hn} {st}", ctx, "", lat, lon, 10, ot, o.id))
        nm = t.get("name")
        if not nm: return
        if "place" in t:
            pop = t.get("population", "")
            rank = PLACE_RANK.get(t["place"], 10) + (5 if pop.isdigit() and int(pop) > 100000 else 0)
            place_rows.append((2, nm, "", t["place"], lat, lon, min(rank, 100), ot, o.id))
            if t["place"] in SETTLEMENTS: settle[scell(lat, lon)].append((nm, lat, lon))
        elif "highway" in t and not hn:
            streets.append((1, nm, ctx, t["highway"], lat, lon, HIGHWAY_RANK.get(t["highway"], 15), ot, o.id))
        else:
            for k in POI:
                if k in t:
                    poi_rows.append((3, nm, ctx, f"{k}={t[k]}", lat, lon, POI_RANK[k], ot, o.id)); break
    def node(self, n):
        if n.tags and n.location.valid(): self.handle(n, "n", n.location.lat, n.location.lon)
    def way(self, w):
        if not w.tags: return
        try: loc = w.nodes[len(w.nodes) // 2].location
        except Exception: return
        if loc.valid(): self.handle(w, "w", loc.lat, loc.lon)

t0 = time.time()
H().apply_file(src, locations=True, idx="flex_mem")
print(f"parsed in {time.time()-t0:.0f}s: addr={len(addr_rows)} street_ways={len(streets)} place={len(place_rows)} poi={len(poi_rows)}")

def nearest_place(lat, lon, rings=3):  # name of the closest city/town/village/suburb/hamlet within ~15 km, or ""
    cy, cx = scell(lat, lon); best, bd = "", float("inf")
    for dy in range(-rings, rings + 1):
        for dx in range(-rings, rings + 1):
            for nm, la, lo in settle.get((cy + dy, cx + dx), ()):
                d = (la - lat) ** 2 + ((lo - lon) * 0.82) ** 2   # cos(36 deg) for NC
                if d < bd: best, bd = nm, d
    return best if bd <= (rings * 0.05) ** 2 else ""

def fill(row):  # fill an empty context from the most common address context nearby, else the nearest place name
    if row[2]: return row
    cy, cx = cell(row[4], row[5]); c = collections.Counter()
    for dy in (0, -1, 1):
        for dx in (0, -1, 1): c.update(grid.get((cy + dy, cx + dx), {}))
        if c: break
    return row[:2] + (c.most_common(1)[0][0] if c else nearest_place(row[4], row[5]),) + row[3:]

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
  osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL);""")
db.executemany("INSERT INTO place(kind,name,context,detail,lat_e7,lon_e7,rank,osm_type,osm_id) VALUES(?,?,?,?,?,?,?,?,?)",
               ((k, n, c, d, round(la * 1e7), round(lo * 1e7), rk, ot, oid) for k, n, c, d, la, lo, rk, ot, oid in rows))
db.execute("""CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
  tokenize='unicode61 remove_diacritics 2', prefix='2 3')""")
db.execute("INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place")
ts = osmium.io.Reader(src).header().get("osmosis_replication_timestamp") or ""
db.executemany("INSERT INTO meta VALUES(?,?)", [("format", "lowbridge-search"), ("version", "1"), ("region", region),
    ("osm_timestamp", ts), ("built_at", datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))])
db.commit(); db.execute("INSERT INTO place_fts(place_fts) VALUES('optimize')"); db.commit(); db.execute("VACUUM"); db.close()
print(f"rows={len(rows)} sqlite_MB={os.path.getsize(out)/1e6:.1f} total {time.time()-t0:.0f}s")
