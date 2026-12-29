"""What makes an OpenStreetMap object a place in the search data: shared by build_search_index.py and ww/patch_search.py."""
POI = ("amenity", "shop", "tourism", "leisure", "office", "healthcare", "craft")
POI_RANK = {"amenity": 30, "tourism": 35, "healthcare": 30, "shop": 25, "leisure": 25, "office": 20, "craft": 15}
# Features that are places to drive to without any key above: (key, values) -> rank.
OTHER_POI = {("aeroway", "aerodrome"): 40, ("boundary", "national_park"): 40}
NOTABLE_RANK = 55     # a place with its own Wikidata or Wikipedia entry: above the other places that share its words
TAG_KEYS = ("amenity", "shop", "cuisine", "brand", "brand:wikidata", "tourism")


def airport_code(t):
    """An IATA code, a three-character FAA one or an ICAO one: an airport and not somebody's airstrip."""
    return any(len(t.get(k, "")) == 3 for k in ("iata", "faa")) or "icao" in t


def private_airfield(t):
    """The FAA gives private-use fields four characters ("13KY")."""
    return (t.get("access") in ("private", "no") or len(t.get("faa", "")) == 4
            or "private" in (t.get("aerodrome:type"), t.get("aerodrome"), t.get("ownership"), t.get("operator:type")))


def feature(t):
    """(detail, rank) for tags that make a place, or None."""
    found = next(((f"{k}={t[k]}", POI_RANK[k]) for k in POI if k in t), None)
    found = found or next(((f"{k}={v}", r) for (k, v), r in OTHER_POI.items() if t.get(k) == v), None)
    if not found:
        return None
    if found[0] == "aeroway=aerodrome" and not airport_code(t):
        # not raised for a Wikidata entry: every airstrip in the FAA's list has one
        return None if private_airfield(t) else found
    # a chain's branch with its own entry stays with the other branches, so the nearest one still comes first
    if ("wikidata" in t or "wikipedia" in t) and "brand" not in t and "brand:wikidata" not in t:
        return found[0], max(found[1], NOTABLE_RANK)
    return found


def relation_wanted(t):   # a named place; boundaries of towns and roads drawn as relations are not places here
    return "name" in t and "place" not in t and "highway" not in t and feature(t) is not None


def site_box(way):
    """(south, west, north, east) of an airport or national park drawn as a way, whose point is the middle of it: the node
    halfway along the outline is on the far fence, kilometres from a terminal. None for anything else."""
    if not any(way.tags.get(k) == v for k, v in OTHER_POI):
        return None
    pts = [(n.location.lat, n.location.lon) for n in way.nodes if n.location.valid()]
    if not pts:
        return None
    lats, lons = [p[0] for p in pts], [p[1] for p in pts]
    return min(lats), min(lons), max(lats), max(lons)


# The same ground under different tags: a park's relation and its label node are often tagged differently.
GREEN = ("leisure=park", "leisure=nature_reserve", "boundary=national_park")
SAME_PLACE_M = 500
