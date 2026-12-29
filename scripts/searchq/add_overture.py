"""Add address points and places of every category to a search index: search 1.4 (docs/interfaces/search.md).

    uv run --with duckdb python -I scripts/searchq/add_overture.py IN.search.sqlite OUT.search.sqlite \
        overture_places_<region>.parquet overture_addresses_<region>.parquet [release]

IN is a v1.3 index (OSM plus the stop and food places of scripts/lb084/merge_overture.py) and is never written: it is copied to
OUT first. The parquet files come from scripts/searchq/fetch_overture.py and are already clipped to one US state.

1. Address points. One `addr_street` row per (street, ZIP, postal city): the house numbers and their positions are one packed
   blob, and only the street name and its context go into full-text search, so six million addresses cost tens of MB and not
   hundreds. Only datasets whose licence is in LICENCES are read; what was read and what was skipped is printed and stored in meta.
2. Places. Overture places outside the stop and food categories (those are merge_overture's, unchanged): open or unknown
   status, confidence >= 0.8, a provider besides Overture and BrightQuery (not asked of a museum, stadium, airport, zoo,
   aquarium or amusement park of confidence >= 0.9), a provider update within 2 years. Deduplicated
   against each other and against every place already in the index (OSM and v1.3 Overture rows win) with merge_overture's rules.
"""
import collections
import datetime
import os
import re
import shutil
import sqlite3
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lb084"))
import merge_overture as mo  # noqa: E402

# Address results carry no credit line in the app, so no source that requires attribution on display (CC-BY) until they do.
LICENCES = {"LicenseRef-Public-Domain-US", "CC0-1.0", "PDDL-1.0"}
RANK = 15                  # below OSM POIs (15 to 35) and the v1.3 stop and food places
MIN_CONFIDENCE = 0.8
# A record with no provider besides Overture's own and BrightQuery is usually a company registration, which is dropped. Large,
# well-known places come that way too ("The Art Institute Of Chicago", confidence 0.97): these kinds are kept when this sure.
LANDMARK_KINDS = {"museum", "stadium_arena", "airport", "zoo", "aquarium", "amusement_park"}
LANDMARK_CONFIDENCE = 0.9
KEEP_CAPS = {"US", "NC", "SR", "SC", "VA", "TN", "GA", "I", "II", "III", "IV", "NE", "NW", "SE", "SW", "FM", "CR", "RR"}


def title_word(w, state):
    if w in KEEP_CAPS or w == state:
        return w
    if re.match(r"^\d", w):
        return w.lower()
    if not w.isupper():
        return w
    return "-".join(p[:1] + p[1:].lower() for p in w.split("-"))


def title(s, state=""):
    return " ".join(title_word(w, state) for w in (s or "").split())


def varint(out, v):
    while v >= 0x80:
        out.append((v & 0x7F) | 0x80)
        v >>= 7
    out.append(v)


def pack(points):
    """points: {house number: (lat_e5, lon_e5)} -> (min lat_e5, min lon_e5, blob of varint triples sorted by number)."""
    lat0, lon0 = min(p[0] for p in points.values()), min(p[1] for p in points.values())
    out, prev = bytearray(), 0
    for n in sorted(points):
        la, lo = points[n]
        varint(out, n - prev)
        varint(out, la - lat0)
        varint(out, lo - lon0)
        prev = n
    return lat0, lon0, bytes(out)


def add_addresses(db, rows, state=""):
    """rows: (number, street, postcode, postal_city, locality, lat, lon) in any order. Returns (streets, house numbers)."""
    groups, shown = collections.defaultdict(dict), {}
    for number, street, postcode, city, locality, lat, lon in rows:
        m = re.match(r"^\s*(\d{1,6})", number or "")
        street = " ".join((street or "").split())
        if not m or not street or lat is None:
            continue
        zc = (postcode or "")[:5]
        key = (street.casefold(), zc, (city or locality or "").casefold())
        groups[key].setdefault(int(m.group(1)), (round(lat * 1e5), round(lon * 1e5)))
        if key not in shown:
            shown[key] = (title(street, state), f"{title(city or locality)} {zc}".strip(), "" if not locality or (locality or "").casefold() == (city or "").casefold() else title(locality))
    db.executescript("""
        CREATE TABLE addr_street(id INTEGER PRIMARY KEY, name TEXT NOT NULL, context TEXT NOT NULL, locality TEXT NOT NULL,
          lat_e5 INTEGER NOT NULL, lon_e5 INTEGER NOT NULL, points BLOB NOT NULL);
        CREATE VIRTUAL TABLE addr_fts USING fts5(name, context, locality, content='addr_street', content_rowid='id',
          tokenize='unicode61 remove_diacritics 2', prefix='2 3');""")
    n = 0
    order = sorted(groups, key=lambda k: (min(groups[k].values())[0] // 5000, min(groups[k].values())[1] // 5000, k))   # nearby rows share pages
    for i, k in enumerate(order, 1):
        lat0, lon0, blob = pack(groups[k])
        n += len(groups[k])
        db.execute("INSERT INTO addr_street VALUES(?,?,?,?,?,?,?)", (i, *shown[k], lat0, lon0, blob))
    db.execute("INSERT INTO addr_fts(addr_fts) VALUES('rebuild')")
    db.execute("INSERT INTO addr_fts(addr_fts) VALUES('optimize')")
    return len(order), n


def place_records(rows, release):
    """rows: dicts of the places parquet. Records for the categories merge_overture does not take, filtered."""
    rel = datetime.date.fromisoformat(release[:10])
    cutoff = rel.replace(year=rel.year - mo.STALE_YEARS).isoformat()
    out = []
    for r in rows:
        name = (r["name"] or "").strip()
        if not name or len(name) > 120 or r["confidence"] is None or r["confidence"] < MIN_CONFIDENCE:
            continue
        if (r["operating_status"] or "open") != "open" or mo.tags(r["cat"], r["basic_category"], name) is not None:
            continue
        ds, ut = list(r["datasets"] or []), list(r["update_times"] or [])
        fresh = [t for d, t in zip(ds, ut) if d not in mo.NOT_PROVIDERS]
        landmark = r["basic_category"] in LANDMARK_KINDS and r["confidence"] >= LANDMARK_CONFIDENCE
        if not [d for d in ds if d not in mo.NOT_PROVIDERS] and not landmark:
            continue
        dated = [t for t in fresh if t]
        if dated and max(dated)[:10] < cutoff:
            continue
        kind = r["basic_category"] or r["cat"] or "place"
        out.append({"id": r["id"], "name": name, "brand": r["brand"] or "", "wikidata": r["brand_wikidata"] or "", "confidence": r["confidence"],
                    "datasets": ds, "licenses": list(r["licenses"] or []), "lat": r["lat"], "lon": r["lon"], "locality": r["locality"] or "",
                    "postcode": r["postcode"] or "", "kind": kind, "tags": ("", kind, "", "")})
    return out


def add_places(db, records):
    deduped = mo.dedupe(records)
    existing = mo.load_osm(db)
    new = mo.unmatched(deduped, existing, far_m=400)
    # a food chain's name outside the food categories is a second listing of a branch ("Domino's Pizza" as a delivery service):
    # as an exact name it would outrank the nearest branch, which OSM calls "Domino's"
    chains = mo.chain_names(existing)
    keys = {k: w for k, w in mo.chain_keys(chains).items() if chains[w][2] == "food"}

    def food_chain(r):
        t = mo.norm(r["brand"] or r["name"])
        return (r["wikidata"] in chains and chains[r["wikidata"]][2] == "food") or any(tuple(t[:i]) in keys for i in range(1, len(t) + 1))
    new = [r for r in new if not food_chain(r)]
    ctx = mo.context_grid(db)
    seen = {r[0] for r in db.execute("SELECT osm_id FROM place WHERE osm_type = 'o'")}
    nid = db.execute("SELECT max(id) FROM place").fetchone()[0] or 0
    # no brand_fts rows: a brand-only match counts as the whole name, right for a gas station and wrong for the hundreds of
    # doctors' listings branded with their health system ("duke" would list them before anything called Duke)
    places, fts, side = [], [], []
    for r in new:
        oid = mo.osm_id(r["id"])
        if oid in seen:
            continue
        seen.add(oid)
        nid += 1
        zc = r["postcode"][:5]
        context = f"{title(r['locality'])} {zc if re.match(r'^[0-9]{5}$', zc) else ''}".strip() if r["locality"] else ctx(r["lat"], r["lon"], "")
        places.append((nid, 3, r["name"], context, f"overture={r['kind']}", round(r["lat"] * 1e7), round(r["lon"] * 1e7), RANK, "o", oid, "overture"))
        fts.append((nid, r["name"], context))
        # the side row exists for the credit line: only Foursquare and AllThePlaces need naming
        if {"Foursquare", "AllThePlaces"} & set(r["datasets"]):
            side.append((nid, r["id"], ";".join(dict.fromkeys(r["datasets"])), ";".join(dict.fromkeys(r["licenses"])), ""))
    db.executemany("INSERT INTO place(id, kind, name, context, detail, lat_e7, lon_e7, rank, osm_type, osm_id, source) VALUES(?,?,?,?,?,?,?,?,?,?,?)", places)
    db.executemany("INSERT INTO place_fts(rowid, name, context) VALUES(?,?,?)", fts)
    db.executemany("INSERT INTO overture_place VALUES(?,?,?,?,?)", side)
    return {"filtered": len(records), "deduped": len(deduped), "added": len(places)}


def main(index, out, places_parquet, addresses_parquet, release="2026-11-18.0"):
    import duckdb
    t0 = time.time()
    assert os.path.abspath(index) != os.path.abspath(out)
    shutil.copyfile(index, out)
    db = sqlite3.connect(out)
    db.execute("PRAGMA journal_mode=OFF")
    meta = dict(db.execute("SELECT key, value FROM meta"))
    if meta.get("version_minor") != "3":
        sys.exit(f"{index} is search 1.{meta.get('version_minor', '0')}: run scripts/lb084/merge_overture.py first")
    con = duckdb.connect()
    mix = con.execute(f"SELECT dataset, license, count(*) FROM '{addresses_parquet}' GROUP BY 1, 2 ORDER BY 3 DESC").fetchall()
    for d, lic, n in mix:
        print(f"addresses: {n:9d}  {d}  {lic}  {'read' if lic in LICENCES else 'SKIPPED (licence not in LICENCES)'}")
    allowed = ",".join(f"'{x}'" for x in sorted(LICENCES))
    cur = con.execute(f"""SELECT number, street, postcode, postal_city, locality, lat, lon FROM '{addresses_parquet}'
        WHERE license IN ({allowed}) ORDER BY street, postcode, postal_city, number, lat, lon""")

    def rows():
        while chunk := cur.fetchmany(100_000):
            yield from chunk
    streets, numbers = add_addresses(db, rows())
    size1 = db.execute("SELECT page_count * page_size FROM pragma_page_count, pragma_page_size").fetchone()[0]
    print(f"addresses: {streets} streets, {numbers} house numbers, +{(size1 - os.path.getsize(index)) / 1e6:.1f} MB, {time.time() - t0:.0f}s")
    cols = ["id", "name", "cat", "basic_category", "brand", "brand_wikidata", "confidence", "operating_status", "datasets", "licenses",
            "update_times", "locality", "postcode", "lat", "lon"]
    recs = place_records((dict(zip(cols, r)) for r in con.execute(f"SELECT {', '.join(cols)} FROM '{places_parquet}' ORDER BY id").fetchall()), release)
    counts = add_places(db, recs)
    print("places:", counts, f"{time.time() - t0:.0f}s")
    db.executemany("INSERT OR REPLACE INTO meta VALUES(?,?)", [
        ("version_minor", "4"), ("address_points", str(numbers)), ("address_streets", str(streets)),
        ("address_sources", "; ".join(f"{d} ({lic})" for d, lic, _ in mix if lic in LICENCES)),
        ("overture_release", release), ("overture_places", str(int(meta.get("overture_places", 0)) + counts["added"]))])
    db.commit()
    for t in ("place_fts", "brand_fts"):
        db.execute(f"INSERT INTO {t}({t}) VALUES('optimize')")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"out: {os.path.getsize(out) / 1e6:.1f} MB (in: {os.path.getsize(index) / 1e6:.1f} MB); total {time.time() - t0:.0f}s")


if __name__ == "__main__":
    main(*sys.argv[1:])
