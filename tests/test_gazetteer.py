"""The bundled place list (scripts/ww/build_gazetteer.py) from a made-up state fragment."""
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import build_gazetteer as g  # noqa: E402
import us_search as us  # noqa: E402
from addr_points import pack  # noqa: E402


def fragment(path):
    db = sqlite3.connect(path)
    db.executescript("""CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT); INSERT INTO meta VALUES('osm_timestamp','2026-12-15T00:00:00Z');
      CREATE TABLE place(t INTEGER, kind INTEGER, name TEXT, context TEXT, detail TEXT, lat_e7 INTEGER, lon_e7 INTEGER, rank INTEGER,
        osm_type TEXT, osm_id INTEGER, source TEXT, a TEXT, b TEXT, c TEXT, d TEXT, e TEXT, f TEXT, g TEXT, h TEXT, i TEXT, j TEXT);
      CREATE TABLE addr(t INTEGER, name TEXT, context TEXT, locality TEXT, lat_e5 INTEGER, lon_e5 INTEGER, points BLOB);""")

    def place(kind, name, ctx, detail, lat, lon, rank):
        db.execute(f"INSERT INTO place VALUES(1,?,?,?,?,?,?,?,'n',1,'osm'{',NULL' * 10})", (kind, name, ctx, detail, round(lat * 1e7), round(lon * 1e7), rank))
    place(2, "Saint Clair's", "", "town", 40.0, -100.0, 75)
    place(2, "Tiny", "", "hamlet", 41.0, -100.0, 30)
    place(0, "1 A St", "Saint Clair's 68001", "", 40.01, -100.0, 10)
    points = pack([(n, 4000000 + n, -10000000) for n in range(1, 301)])
    db.execute("INSERT INTO addr VALUES(1,'B Street','Saint Clair''s 68001','',?,?,?)", points)
    db.execute("INSERT INTO addr VALUES(1,'C Street','Mailtown 68002','',?,?,?)", points)
    db.commit()
    db.close()
    us.pack_fragment(Path(path), Path(path).with_suffix(".sqlite"))


def test_key():
    assert g.key("Saint Clair's") == "st clairs"
    assert g.key("Cañon City") == "canon city"
    assert g.key("Winston-Salem") == "winston salem"


def test_rows(tmp_path):
    fragment(tmp_path / "nebraska.raw")
    rows = {(r[0], r[3]): r for r in g.rows_for("nebraska", tmp_path / "nebraska.sqlite")}
    town = rows["st clairs", g.KIND["town"]]
    assert town[1:3] == ("Saint Clair's", "NE") and town[4:6] == (40.0, -100.0) and town[6] == 301
    assert rows["68001", g.KIND["zip"]][1] == "Saint Clair's" and rows["68001", g.KIND["zip"]][6] == 301
    assert rows["mailtown", g.KIND["postal"]][6] == 300          # a postal city that OSM has no settlement for
    assert ("tiny", g.KIND["hamlet"]) not in rows                 # no addresses: found in its shard only
    assert rows["nebraska", g.KIND["state"]][1] == "Nebraska"
