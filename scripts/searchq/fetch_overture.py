"""Fetch the Overture Maps inputs for one US state: places of every category, address points, locality divisions.

    uv run --with duckdb python -I scripts/searchq/fetch_overture.py NC north-carolina data/searchq [release]

Writes OUT/overture_places_<region>.parquet, OUT/overture_addresses_<region>.parquet and OUT/overture_localities_<region>.parquet,
each clipped to the state (places and localities by its division_area polygon, addresses by their state field). Existing
files are kept. Reads the public S3 bucket with DuckDB; nothing needs an account.
"""
import os
import sys
import time

code, region, out = sys.argv[1], sys.argv[2], sys.argv[3]
release = sys.argv[4] if len(sys.argv) > 4 else "2026-11-18.0"

import duckdb

con = duckdb.connect()
con.execute("INSTALL httpfs; LOAD httpfs; INSTALL spatial; LOAD spatial; SET s3_region='us-west-2'; SET memory_limit='3GB';")


def src(theme, kind):
    return f"read_parquet('s3://overturemaps-us-west-2/release/{release}/theme={theme}/type={kind}/*', hive_partitioning=1)"


def copy(name, sql):
    path = os.path.join(out, f"overture_{name}_{region}.parquet")
    if os.path.exists(path):
        print(path, "exists, kept")
        return
    t0 = time.time()
    con.execute(f"COPY ({sql}) TO '{path}.tmp' (FORMAT parquet, COMPRESSION zstd)")
    os.rename(path + ".tmp", path)
    n = con.sql(f"SELECT count(*) FROM '{path}'").fetchall()[0][0]
    print(f"{path}: {n} rows, {os.path.getsize(path) / 1e6:.0f} MB, {time.time() - t0:.0f}s")


os.makedirs(out, exist_ok=True)
con.execute(f"""CREATE TEMP TABLE state AS SELECT geometry AS g, bbox AS b FROM {src('divisions', 'division_area')}
    WHERE country = 'US' AND region = 'US-{code}' AND subtype = 'region' AND class = 'land'""")
x0, x1, y0, y1 = con.sql("SELECT min(b.xmin), max(b.xmax), min(b.ymin), max(b.ymax) FROM state").fetchall()[0]
box = f"bbox.xmin BETWEEN {x0} AND {x1} AND bbox.ymin BETWEEN {y0} AND {y1}"
inside = "EXISTS (SELECT 1 FROM state WHERE ST_Intersects(state.g, p.geometry))"

copy("places", f"""SELECT id, names.primary AS name, taxonomy.primary AS cat, basic_category, brand.names.primary AS brand,
    brand.wikidata AS brand_wikidata, confidence, operating_status,
    list_transform(sources, lambda s: s.dataset) AS datasets, list_transform(sources, lambda s: s.license) AS licenses,
    list_transform(sources, lambda s: s.update_time) AS update_times,
    addresses[1].freeform AS street_address, addresses[1].locality AS locality, addresses[1].postcode AS postcode,
    addresses[1].region AS region, ST_X(geometry) AS lon, ST_Y(geometry) AS lat
  FROM {src('places', 'place')} p WHERE {box} AND {inside}""")
copy("addresses", f"""SELECT number, street, postcode, postal_city, address_levels[2].value AS locality,
    round((bbox.xmin + bbox.xmax) / 2, 6) AS lon, round((bbox.ymin + bbox.ymax) / 2, 6) AS lat,
    sources[1].dataset AS dataset, sources[1].license AS license
  FROM {src('addresses', 'address')} WHERE country = 'US' AND address_levels[1].value = '{code}' AND {box}
  ORDER BY street, postcode""")
copy("localities", f"""SELECT id, names.primary AS name, subtype, class, population, ST_X(geometry) AS lon, ST_Y(geometry) AS lat
  FROM {src('divisions', 'division')} p WHERE country = 'US' AND region = 'US-{code}' AND subtype IN ('locality', 'neighborhood')""")
