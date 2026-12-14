"""Build a small on-device-style geocoder index (SQLite FTS5) from an OSM PBF and report sizes.
Run: uv run --with osmium python -I build_fts.py IN.pbf OUT.sqlite   (python -I = isolated mode)
Rows: addresses (addr:housenumber + addr:street), named streets (deduped by name+postcode/city), places, named POIs.
"""
import sys, os, sqlite3, gzip, shutil, time
import osmium
src, out = sys.argv[1], sys.argv[2]
if os.path.exists(out): os.remove(out)
db = sqlite3.connect(out)
db.execute("PRAGMA page_size=4096")
db.execute("CREATE TABLE p(id INTEGER PRIMARY KEY, kind INT, name TEXT, sub TEXT, lat INT, lon INT)")  # lat/lon as 1e-5 deg ints
POI = ("amenity","shop","tourism","leisure","office","healthcare","craft")
rows = []; seen_streets = set(); cnt = {"addr":0,"street":0,"place":0,"poi":0}
def add(kind, name, sub, lat, lon):
    rows.append((kind, name, sub, int(round(lat*1e5)), int(round(lon*1e5))))
def handle(o, lat, lon):
    t = o.tags
    hn = t.get("addr:housenumber")
    city = t.get("addr:city") or ""; pc = t.get("addr:postcode") or ""
    if hn and t.get("addr:street"):
        add(0, f"{hn} {t['addr:street']}", f"{city} {pc}".strip(), lat, lon); cnt["addr"]+=1
    nm = t.get("name")
    if not nm: return
    if "place" in t:
        add(2, nm, t["place"], lat, lon); cnt["place"]+=1
    elif "highway" in t and not hn:
        k = (nm, round(lat/0.05), round(lon/0.05))  # coarse ~5km cell so same-named streets in different towns stay distinct
        if k not in seen_streets:
            seen_streets.add(k); add(1, nm, t.get("tiger:county",""), lat, lon); cnt["street"]+=1
    elif any(x in t for x in POI):
        add(3, nm, city, lat, lon); cnt["poi"]+=1
class H(osmium.SimpleHandler):
    def node(self, n):
        if n.tags and n.location.valid(): handle(n, n.location.lat, n.location.lon)
    def way(self, w):
        if not w.tags: return
        try: loc = w.nodes[len(w.nodes)//2].location
        except Exception: return
        if loc.valid(): handle(w, loc.lat, loc.lon)
t0=time.time()
H().apply_file(src, locations=True, idx="flex_mem")
print("parsed", cnt, f"{time.time()-t0:.0f}s")
db.executemany("INSERT INTO p(kind,name,sub,lat,lon) VALUES(?,?,?,?,?)", rows)
db.execute("CREATE VIRTUAL TABLE f USING fts5(name, sub, content='p', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3')")
db.execute("INSERT INTO f(rowid,name,sub) SELECT id,name,sub FROM p")
db.commit(); db.execute("VACUUM"); db.close()
sz = os.path.getsize(out)
with open(out,'rb') as a, gzip.open(out+'.gz','wb',9) as b: shutil.copyfileobj(a,b)
print(f"rows={len(rows)} sqlite_MB={sz/1e6:.1f} gzip_MB={os.path.getsize(out+'.gz')/1e6:.1f}")
# sanity query
d = sqlite3.connect(out)
for q in ('"main st"*','raleigh*','"chapel hill"*'):
    print(q, d.execute("SELECT p.name,p.sub FROM f JOIN p ON p.id=f.rowid WHERE f MATCH ? LIMIT 3",(q,)).fetchall())
