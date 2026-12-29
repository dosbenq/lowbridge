"""How many boarding gates OpenStreetMap maps inside each airport of the app's places table: airport-gates.tsv.

It is how search tells an airport with flights from a private-plane field (docs/interfaces/search.md, "Stop categories"): names do not
(Smith-Reynolds International has none, Boeing Field neither, Seattle-Tacoma has a hundred).

    osmium tags-filter us.osm.pbf nwr/aeroway=aerodrome nwr/aeroway=gate -o aero.osm.pbf
    uv run --with osmium,shapely python -I scripts/landmarks/airport_gates.py aero.osm.pbf \\
        app/Search/Sources/LowbridgeSearch/landmarks.tsv app/Search/Sources/LowbridgeSearch/airport-gates.tsv

Columns: the airport's OSM id as in landmarks.tsv, gates. Airports without one are left out.
Contains data (c) OpenStreetMap contributors (ODbL).
"""
import json
import sys

import osmium
import shapely
from shapely.geometry import Point, shape


def main(src, table, out):
    with open(table, encoding="utf-8") as f:
        rows = (line.split("\t") for line in f)
        wanted = {r[0] for r in rows if r[3] == "aeroway=aerodrome"}
    fab, ports, gates = osmium.geom.GeoJSONFactory(), {}, []
    for o in osmium.FileProcessor(src).with_areas():
        kind = o.tags.get("aeroway")
        if o.is_node():
            if kind == "gate":
                gates.append(Point(o.location.lon, o.location.lat))
            elif kind == "aerodrome" and f"n{o.id}" in wanted:
                ports[f"n{o.id}"] = Point(o.location.lon, o.location.lat).buffer(0.012)   # about 1 km around a point
        elif o.is_area() and kind == "aerodrome":
            osm = ("w" if o.from_way() else "r") + str(o.orig_id())
            if osm in wanted:
                ports[osm] = shape(json.loads(fab.create_multipolygon(o)))
    tree = shapely.STRtree(gates)
    counts = {osm: len(tree.query(ground, predicate="intersects")) for osm, ground in ports.items()}
    with open(out, "w", encoding="utf-8") as f:
        f.writelines(f"{osm}\t{n}\n" for osm, n in sorted(counts.items()) if n)
    print(f"{sum(1 for n in counts.values() if n)} airports with gates, of {len(ports)}")


if __name__ == "__main__":
    main(*sys.argv[1:])
