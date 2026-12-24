"""Build app/Search/Sources/LowbridgeSearch/ev-chargers.tsv: what OpenStreetMap says about each US charger.

The search index has a charger's name and place only, so the plugs, speed and access tags ship in this small table, keyed by
OSM id. The tags are read from Overture Maps' base/infrastructure layer (OpenStreetMap data, ODbL-1.0), a public S3 bucket.

Run (credentials must be unset, the bucket is anonymous):
  uv run --with duckdb python -I scripts/ev/build_chargers.py 2026-12-16.0 app/Search/Sources/LowbridgeSearch/ev-chargers.tsv

One line per charger that has something to say: osm id, plugs ("N250,C,J7.2"; letter plus top kW when tagged), kW tagged for the
whole station, access ("c" customers only, "r" not for public use).
"""
import re
import sys

PLUGS = {  # OSM socket key -> letter
    "nacs": "N", "tesla_supercharger": "N", "tesla_destination": "N", "tesla": "N", "tesla_standard": "N",
    "type1_combo": "C", "type2_combo": "C", "type1": "J", "type1_cable": "J", "j1772": "J",
    "chademo": "H", "type2": "T", "type2_cable": "T", "nema_5_15": "O", "nema_5_20": "O", "nema_14_50": "O",
}
ORDER = "NCJHTO"
RESTRICTED = {"private", "no", "employees", "permit", "military", "delivery"}
CUSTOMERS = {"customers", "destination"}


def kilowatts(text):
    """The largest power in "250", "7.2 kW", "50kW;150kW" or "22000 W"; None when it is not a plausible charger power."""
    best = None
    for number, unit in re.findall(r"(\d+(?:\.\d+)?)\s*([kKmM]?[wW])?(?![\w.])", text or ""):
        value = float(number)
        if unit == "W" or (not unit and value > 1000):
            value /= 1000
        elif unit.lower() == "mw":
            value *= 1000
        if 1 <= value <= 500:
            best = max(best or 0, value)
    return best


def short(value):
    return "" if value is None else f"{value:g}"


def row(tags):
    """(plugs, station kW, access) for one charger's tags, or None when they say nothing we show."""
    plugs = {}
    for key, value in tags.items():
        m = re.fullmatch(r"socket:([a-z0-9_]+)", key)
        if not m or m[1] not in PLUGS or str(value).strip().lower() in ("", "0", "no", "none"):
            continue
        letter, power = PLUGS[m[1]], kilowatts(tags.get(key + ":output"))
        plugs[letter] = max(filter(None, (plugs.get(letter), power)), default=None)
    station = kilowatts(tags.get("charging_station:output") or tags.get("output") or tags.get("maxpower"))
    access = str(tags.get("access", "")).strip().lower()
    access = "r" if access in RESTRICTED else "c" if access in CUSTOMERS else ""
    text = ",".join(p + short(plugs[p]) for p in ORDER if p in plugs)
    return (text, short(station), access) if text or station or access else None


def main(release, out):
    import duckdb

    con = duckdb.connect()
    con.execute("INSTALL httpfs; LOAD httpfs; SET s3_region='us-west-2'")
    src = f"s3://overturemaps-us-west-2/release/{release}/theme=base/type=infrastructure/*.parquet"
    # the 50 states and territories: the Americas side of the date line, and the western Aleutians past it
    found = con.execute(f"""SELECT sources[1].record_id, source_tags FROM read_parquet('{src}')
        WHERE class='charging_station' AND ((bbox.xmin BETWEEN -180 AND -64 AND bbox.ymin BETWEEN 17 AND 72)
          OR (bbox.xmin > 172 AND bbox.ymin BETWEEN 50 AND 56))""").fetchall()
    write(found, release, out)


def write(found, release, out):
    """`found`: (record id "n123@4", tags) pairs."""
    lines = {}
    for record, tags in found:
        r = row(dict(tags or {}))
        if r and record:
            lines[record.split("@")[0]] = "\t".join(r).rstrip("\t")
    with open(out, "w") as f:
        f.write(f"# OpenStreetMap contributors, ODbL-1.0, via Overture Maps {release}. scripts/ev/build_chargers.py\n")
        for osm in sorted(lines):
            f.write(f"{osm}\t{lines[osm]}\n")
    print(f"chargers={len(found)} rows={len(lines)}")


if __name__ == "__main__":
    main(*sys.argv[1:3])
