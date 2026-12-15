"""Fetch a small offline elevation pack for the Terrain look (LB-021).

Terrarium PNG tiles from the keyless AWS Terrain Tiles bucket (s3://elevation-tiles-prod, no account, no cost),
North Carolina at z5-10 and the Triangle at z11-12, packed into data/lb021/terrain.mbtiles and converted with the
pmtiles CLI (data/lb013/bin, from get_nc_tiles.sh) to data/lb021/terrain.pmtiles.
Attribution (tilezen/joerd docs/attribution.md): 3DEP, SRTM and GMTED2010 courtesy of the U.S. Geological Survey;
ETOPO1 courtesy of NOAA.
  python3 -I app/scripts/get_terrain.py
"""
import math
import pathlib
import sqlite3
import subprocess
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / "data/lb021"
URL = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
NC = (-84.33, 33.84, -75.45, 36.59)
TRIANGLE = (-79.3, 35.6, -78.3, 36.25)
PLAN = [(z, NC) for z in range(5, 11)] + [(z, TRIANGLE) for z in (11, 12)]


def tile(lon, lat, z):
    n = 2 ** z
    y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n
    return int((lon + 180) / 360 * n), int(y)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    mb = OUT / "terrain.mbtiles"
    db = sqlite3.connect(mb)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS metadata (name TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS tiles (zoom_level INT, tile_column INT, tile_row INT, tile_data BLOB,
                                          PRIMARY KEY (zoom_level, tile_column, tile_row));""")
    meta = {"name": "terrain", "format": "png", "type": "baselayer", "minzoom": "5", "maxzoom": "12",
            "bounds": ",".join(map(str, NC)), "encoding": "terrarium",
            "attribution": "3DEP, SRTM, GMTED2010: USGS; ETOPO1: NOAA (AWS Terrain Tiles)"}
    db.executemany("INSERT OR REPLACE INTO metadata VALUES (?, ?)", meta.items())
    fetched = total = 0
    for z, (w, s, e, n) in PLAN:
        (x0, y0), (x1, y1) = tile(w, n, z), tile(e, s, z)
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                row = (1 << z) - 1 - y  # MBTiles rows are TMS (y flipped)
                if db.execute("SELECT 1 FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?",
                              (z, x, row)).fetchone():
                    continue
                data = urllib.request.urlopen(URL.format(z=z, x=x, y=y), timeout=30).read()
                db.execute("INSERT INTO tiles VALUES (?, ?, ?, ?)", (z, x, row, data))
                fetched += 1
                total += len(data)
        db.commit()
    db.close()
    print(f"fetched {fetched} tiles, {total / 1e6:.1f} MB")
    pm = OUT / "terrain.pmtiles"
    pm.unlink(missing_ok=True)
    subprocess.run([ROOT / "data/lb013/bin/pmtiles", "convert", mb, pm], check=True)
    print(pm, f"{pm.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
