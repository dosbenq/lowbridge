"""The app's table of well-known places (docs/interfaces/search.md, "Well-known places"): landmarks.tsv.

The published search data lacks most places that OpenStreetMap maps as relations (the Art Institute of Chicago, the Met, Wrigley
Field) and every airport, and its ranking cannot tell a museum from the parking lot named after it. This table holds the places
with their own Wikidata or Wikipedia entry, so search finds them by name until the published data does.

Input: the US, cut and filtered with osmium-tool (referenced objects are kept, so relations have their geometry):

    osmium tags-filter us.osm.pbf nwr/wikidata nwr/wikipedia n/place=city,town -o notable.osm.pbf
    osmium getid -r us.osm.pbf r148838 -o border.osm.pbf && osmium export border.osm.pbf --geometry-types=polygon -o us.geojson
    osmium extract -p us.geojson --strategy=smart notable.osm.pbf -o notable-us.osm.pbf
    uv run --with osmium python -I scripts/landmarks/build_landmarks.py notable-us.osm.pbf app/Search/Sources/LowbridgeSearch/landmarks.tsv

Columns: OSM id (n, w or r and a number), latitude, longitude, kind (the OSM tag), fame 1 to 9, town, name, other names ("|").
Contains data (c) OpenStreetMap contributors (ODbL).
"""
import collections
import math
import os
import re
import sys

import osmium

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from osm_relations import relations  # noqa: E402

# (key, value) -> True when a Wikidata id is enough; False for kinds that are mostly markers, chapels and stops,
# which need several translations of the name (FEW_NAMES) to count, unless mapped as a relation: the search data has none of those.
KINDS = {
    **{("tourism", v): True for v in ("museum", "theme_park", "zoo", "aquarium", "attraction")},
    ("tourism", "gallery"): False, ("tourism", "viewpoint"): False,
    **{("amenity", v): True for v in ("university", "college", "theatre", "arts_centre", "exhibition_centre", "conference_centre", "events_venue", "marketplace")},
    **{("amenity", v): False for v in ("library", "townhall", "hospital", "place_of_worship", "courthouse", "bus_station", "ferry_terminal")},
    **{("leisure", v): True for v in ("stadium", "water_park")},
    **{("leisure", v): False for v in ("park", "garden", "nature_reserve", "sports_centre")},
    ("aeroway", "aerodrome"): True, ("shop", "mall"): True,
    **{("man_made", v): False for v in ("bridge", "tower", "pier", "lighthouse", "observatory", "obelisk")},
    **{("historic", v): False for v in ("monument", "memorial", "castle", "fort", "ship", "building", "yes", "district")},
    ("boundary", "national_park"): True, ("boundary", "protected_area"): False,
    ("railway", "station"): False, ("public_transport", "station"): False,
    ("building", "stadium"): True, ("building", "museum"): True, ("building", "train_station"): False,
}
FEW_NAMES = 3
# A building this tall with its own Wikidata entry and FEW_NAMES translations is known by name whatever it is used for (Willis Tower).
TALL_M = 150
OTHER_NAMES = ("short_name", "alt_name", "official_name", "name:en", "loc_name", "old_name", "nickname")


def fame(tags):
    """1 to 9, from how many languages have their own name for the place: OpenStreetMap's best sign that it is widely known."""
    n = sum(1 for k in tags if re.match(r"^name:[a-z]{2,3}(-[A-Za-z]+)?$", k) and k != "name:en")
    level = 1 + sum(n >= x for x in (1, 3, 6, 10, 16, 24))
    return min(9, level + ("wikipedia" in tags) + (tags.get("tourism") in ("museum", "theme_park", "zoo", "aquarium"))), n


def metres_tall(tags):
    m = re.match(r"\s*(\d+(?:\.\d+)?)\s*(m|$)", tags.get("height", ""))
    return float(m.group(1)) if m else 0.0


def landmark(tags, relation=False):
    """(kind, fame) when the tags are a well-known place with a name, else None."""
    if "name" not in tags or not ("wikidata" in tags or "wikipedia" in tags):
        return None
    kind = next(((k, v) for k, v in KINDS if tags.get(k) == v), None)
    if kind is None and "building" in tags and "wikidata" in tags and metres_tall(tags) >= TALL_M and fame(tags)[1] >= FEW_NAMES:
        return "building=skyscraper", fame(tags)[0]
    if kind is None:
        return None
    if kind == ("aeroway", "aerodrome") and "iata" not in tags:
        return None
    level, translations = fame(tags)
    if not KINDS[kind] and translations < FEW_NAMES and not relation:
        return None
    return f"{kind[0]}={kind[1]}", level


def other_names(tags):
    out = []
    for k in OTHER_NAMES:
        out += [x.strip() for x in tags.get(k, "").split(";")]
    if tags.get("aeroway") == "aerodrome" and tags.get("iata"):
        out.append(tags["iata"] + " Airport")
    seen, kept = {tags["name"].casefold()}, []
    for x in out:
        x = re.sub(r"[\t|\r\n]+", " ", x)
        if x and x.casefold() not in seen:
            seen.add(x.casefold())
            kept.append(x)
    return kept


def metres(a, b):
    p = math.pi / 180
    h = math.sin((b[0] - a[0]) * p / 2) ** 2 + math.cos(a[0] * p) * math.cos(b[0] * p) * math.sin((b[1] - a[1]) * p / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


def one_each(rows):
    """One row per place: of the same name within 1 km (an outline and its building, a station's parts), the most famous."""
    by_name, kept = collections.defaultdict(list), []
    for r in sorted(rows, key=lambda r: (-r["fame"], {"r": 0, "w": 1, "n": 2}[r["osm"][0]], r["osm"])):
        same = by_name[r["name"].casefold()]
        if not any(metres(r["at"], o) < 1000 for o in same):
            same.append(r["at"])
            kept.append(r)
    return kept


def town_of(towns, at):
    """The nearest city within 25 km, a town only when no city is near."""
    best = None
    for cell in ((round(at[0] * 4) + dy, round(at[1] * 4) + dx) for dy in (-1, 0, 1) for dx in (-1, 0, 1)):
        for name, where, city in towns.get(cell, ()):
            d = metres(at, where)
            if d < 25000 and (best is None or (not city, d) < best[0]):
                best = ((not city, d), name)
    return best[1] if best else ""


def read(path):
    rows, towns = [], collections.defaultdict(list)

    def add(osm, tags, lat, lon):
        found = landmark(tags, relation=osm[0] == "r")
        if found:
            rows.append({"osm": osm, "at": (lat, lon), "kind": found[0], "fame": found[1], "name": re.sub(r"[\t\r\n]+", " ", tags["name"]).strip(),
                         "other": other_names(tags), "town": tags.get("addr:city", "")})

    for o in osmium.FileProcessor(path, osmium.osm.NODE | osmium.osm.WAY).with_locations():
        if not o.tags:
            continue
        tags = dict(o.tags)
        if o.is_node():
            if tags.get("place") in ("city", "town") and "name" in tags:
                towns[(round(o.location.lat * 4), round(o.location.lon * 4))].append((tags["name"], (o.location.lat, o.location.lon), tags["place"] == "city"))
            add(f"n{o.id}", tags, o.location.lat, o.location.lon)
        elif landmark(tags):
            pts = [(n.location.lat, n.location.lon) for n in o.nodes if n.location.valid()]
            if pts:
                lats, lons = [p[0] for p in pts], [p[1] for p in pts]
                add(f"w{o.id}", tags, (min(lats) + max(lats)) / 2, (min(lons) + max(lons)) / 2)
    for rid, tags, lat, lon in relations(path, lambda t: landmark(t, relation=True) is not None):
        add(f"r{rid}", tags, lat, lon)
    rows = one_each(rows)
    for r in rows:
        r["town"] = re.sub(r"[\t\r\n]+", " ", r["town"] or town_of(towns, r["at"]))
    return rows


def main(src, out):
    rows = read(src)
    with open(out, "w", encoding="utf-8") as f:
        for r in sorted(rows, key=lambda r: (r["name"].casefold(), r["osm"])):
            f.write("\t".join((r["osm"], f"{r['at'][0]:.5f}", f"{r['at'][1]:.5f}", r["kind"], str(r["fame"]), r["town"], r["name"], "|".join(r["other"]))) + "\n")
    print(f"{len(rows)} places, {os.path.getsize(out) / 1e6:.1f} MB")
    for k, n in collections.Counter(r["kind"] for r in rows).most_common():
        print(f"  {k} {n}")
    print("by OSM type:", dict(collections.Counter(r["osm"][0] for r in rows)))


if __name__ == "__main__":
    main(*sys.argv[1:])
