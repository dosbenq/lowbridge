"""Per-country speed conventions: unit of bare maxspeed numbers, default speeds for untagged roads,
timezone, and country auto-detection from the extract's header bbox. See docs/interfaces/graph.md."""
import osmium

# Countries whose bare maxspeed numbers are mph: UK and US by convention, Liberia and Myanmar per OSM wiki.
# (The OSM Key:maxspeed default is km/h; mph is only assumed here for these countries.)
MPH_COUNTRIES = {"US", "GB", "LR", "MM"}

# Default speeds per road class in the country's own unit (mph if in MPH_COUNTRIES, else km/h).
# "link" holds the *_link overrides; classes not listed fall back to the main class value.
# Values marked (wiki) in graph.md come from the OSM "Default speed limits" page, the rest are builder choices.
COUNTRIES = {
    "US": dict(tz="America/New_York",
               road=dict(motorway=65, trunk=55, primary=45, secondary=45, tertiary=35, unclassified=35,
                         residential=25, living_street=10, service=15),
               link=dict(motorway=45, trunk=35, primary=30, secondary=30, tertiary=25)),
    "DE": dict(tz="Europe/Berlin",
               road=dict(motorway=130, trunk=100, primary=80, secondary=70, tertiary=60, unclassified=50,
                         residential=30, living_street=7, service=20),
               link=dict(motorway=60, trunk=50, primary=50, secondary=50, tertiary=40)),
    "IN": dict(tz="Asia/Kolkata",
               road=dict(motorway=120, trunk=70, primary=70, secondary=60, tertiary=50, unclassified=40,
                         residential=30, living_street=10, service=15),
               link=dict(motorway=50, trunk=40, primary=40, secondary=40, tertiary=30)),
}
COUNTRIES["GB"] = dict(tz="Europe/London",
                       road=dict(motorway=70, trunk=60, primary=50, secondary=40, tertiary=30, unclassified=30,
                                 residential=30, living_street=10, service=15),
                       link=dict(motorway=40, trunk=40, primary=30, secondary=30, tertiary=30))

# Implicit maxspeed zone values the OSM wiki (Key:maxspeed) documents with a number, in km/h.
# Zones documented as "none"/"walk" (DE:motorway, DE:living_street) are deliberately absent -> untagged.
ZONES = {"de:urban": 50, "de:rural": 100, "in:urban": 70, "in:rural": 70, "in:motorway": 120}  # lower case

# Coarse [min_lon, min_lat, max_lon, max_lat] boxes. An extract is auto-detected only when its whole header bbox
# fits inside one box (MARGIN degrees of slack), so Canada, Mexico, Ireland, Austria etc. need --country.
# Neighbours surrounded by a box (Nepal, Sri Lanka, Bangladesh in IN) still match; their bare speeds are km/h anyway.
BBOX = [("DE", (5.7, 47.2, 15.1, 55.1)), ("GB", (-8.7, 49.8, 1.8, 60.9)), ("IN", (68.0, 6.0, 97.5, 36.0)),
        ("US", (-179.2, 18.8, -66.9, 71.5))]
MARGIN = 0.1


def detect(path):
    """Country code if the extract's whole header bbox lies in one known country box; else ValueError."""
    box = osmium.io.Reader(path).header().box()
    if not box.valid():
        raise ValueError(f"{path}: no bounding box in header; pass --country")
    x0, y0, x1, y1 = box.bottom_left.lon, box.bottom_left.lat, box.top_right.lon, box.top_right.lat
    return detect_bbox((x0, y0, x1, y1), path)


def detect_bbox(b, what="extract"):
    for code, (a0, b0, a1, b1) in BBOX:
        if a0 - MARGIN <= b[0] and b0 - MARGIN <= b[1] and b[2] <= a1 + MARGIN and b[3] <= b1 + MARGIN:
            return code
    raise ValueError(f"{what}: bbox {tuple(round(v, 2) for v in b)} is not inside one known country; pass --country")


def defaults_kmh(code):
    """-> (road, link) dicts of class name -> km/h float."""
    c, f = COUNTRIES[code], 1.609344 if code in MPH_COUNTRIES else 1.0
    road = {k: v * f for k, v in c["road"].items()}
    return road, {k: v * f for k, v in c["link"].items()}
