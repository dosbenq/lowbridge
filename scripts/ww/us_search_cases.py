"""Spot-check queries for any part of the US, in the format of scripts/searchq/make_eval.py, to run with us_search_gate.py or score_eval.py.

  uv run --with duckdb python -I scripts/ww/us_search_cases.py OUT.jsonl N "label,west,south,east,north[,focus_lat,focus_lon]" ...

For each box, N businesses are drawn (seeded) from Overture places: two address queries from the business's own street address (a source the
address points are not built from) and two name queries (the places are in the index, so these say "can be found", not coverage). The user
stands 2 to 12 km from the target, or at the given point for every query of the box, which is how the state-line check is made.
"""
import json
import math
import random
import re
import sys

import duckdb

out, n, specs = sys.argv[1], int(sys.argv[2]), [s.split(",") for s in sys.argv[3:]]
con = duckdb.connect()
con.execute("INSTALL httpfs; LOAD httpfs; SET s3_region='us-west-2'; SET memory_limit='2GB';")
boxes = " OR ".join(f"(bbox.xmin BETWEEN {s[1]} AND {s[3]} AND bbox.ymin BETWEEN {s[2]} AND {s[4]})" for s in specs)
rows = con.sql(f"""SELECT names.primary, addresses[1].freeform, addresses[1].locality, bbox.ymin, bbox.xmin, id
  FROM read_parquet('s3://overturemaps-us-west-2/release/2026-11-18.0/theme=places/type=place/*')
  WHERE ({boxes}) AND confidence >= 0.95 AND operating_status = 'open' AND addresses[1].country = 'US'
    AND addresses[1].freeform IS NOT NULL AND addresses[1].locality IS NOT NULL
    AND len(list_filter(sources, lambda s: s.dataset NOT IN ('Overture', 'Overture-signals', 'BrightQuery'))) > 0 ORDER BY id""").fetchall()
rng, i = random.Random(20261217), 0
with open(out, "w") as f:
    for s in specs:
        label, w, so, e, no = s[0], *map(float, s[1:5])
        pool = [r for r in rows if w <= r[4] <= e and so <= r[3] <= no]
        rng.shuffle(pool)
        k = 0
        for name, free, city, lat, lon, _ in pool:
            street = free.split(",")[0].strip()
            street = re.split(r"\s+(?:ste|suite|unit|#|apt)\b|\s*#", street, flags=re.I)[0]
            if not re.match(r"^\d{1,6}\s+[A-Za-z0-9]", street) or len(street.split()) < 3 or not re.match(r"^[\x20-\x7e]+$", name or ""):
                continue
            if len(s) > 5:
                focus = [float(s[5]), float(s[6])]
            else:
                d, b = rng.uniform(2, 12), rng.uniform(0, 2 * math.pi)
                focus = [round(lat + d / 111 * math.cos(b), 5), round(lon + d / (111 * math.cos(math.radians(lat))) * math.sin(b), 5)]
            addr = {"kind": "address", "addr": street, "lat": lat, "lon": lon}
            poi = {"kind": "poi", "name": name, "lat": lat, "lon": lon}
            for cls, q, truth in (("addr", street, addr), ("addr_city", f"{street} {city}", addr), ("name", name, poi), ("name_city", f"{name} {city}", poi)):
                i += 1
                f.write(json.dumps({"id": f"{label}:{i}", "cls": f"{label}:{cls}", "q": q, "focus": focus, "split": "held", "truth": truth}) + "\n")
            k += 1
            if k == n:
                break
        print(label, k, "businesses of", len(pool))
