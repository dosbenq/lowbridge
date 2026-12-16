"""WW-12 (#297): clip a search index to a polygon (WKT file). The cloud has no Geofabrik NC extract, so the NC index is built from a
bounding box cut of the OSM planet (scripts/ww/README in results/ww/WW-12.md) and clipped to the Overture US-NC land polygon here.

    uv run --with shapely python -I scripts/ww/clip_index.py IN.search.sqlite NC.wkt OUT.search.sqlite

Deletes every place row whose point is outside the polygon (and its poi_tag row), rebuilds place_fts and brand_fts, vacuums.
"""
import re, shutil, sqlite3, sys, unicodedata
import numpy as np, shapely
from shapely import wkt

src, wktf, out = sys.argv[1:4]
shutil.copy(src, out)
poly = wkt.loads(open(wktf).read()); shapely.prepare(poly)
db = sqlite3.connect(out)
ids, la, lo = zip(*db.execute("SELECT id, lat_e7, lon_e7 FROM place"))
inside = shapely.contains_xy(poly, np.array(lo) / 1e7, np.array(la) / 1e7)
drop = [(i,) for i, k in zip(ids, inside) if not k]
db.executemany("DELETE FROM place WHERE id=?", drop)
db.execute("DELETE FROM poi_tag WHERE id NOT IN (SELECT id FROM place)")
if db.execute("SELECT 1 FROM sqlite_master WHERE name='overture_place'").fetchone():
    db.execute("DELETE FROM overture_place WHERE id NOT IN (SELECT id FROM place)")
def words(s): return re.findall(r"[^\W_]+", unicodedata.normalize("NFKD", s.casefold()).encode("ascii", "ignore").decode())
db.execute("DROP TABLE place_fts"); db.execute("DROP TABLE brand_fts")
db.execute("""CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id',
  tokenize='unicode61 remove_diacritics 2', prefix='2 3')""")
db.execute("INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place")
db.execute("CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3')")
db.executemany("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", [(i, b) for i, n, b in db.execute(
    "SELECT p.id, p.name, t.brand FROM place p JOIN poi_tag t ON t.id=p.id WHERE t.brand != ''") if not set(words(b)) <= set(words(n))])
db.commit()
db.execute("INSERT INTO place_fts(place_fts) VALUES('optimize')"); db.execute("INSERT INTO brand_fts(brand_fts) VALUES('optimize')")
db.commit(); db.execute("VACUUM"); db.close()
print(f"dropped {len(drop)} rows outside the polygon; kept {int(inside.sum())}")
