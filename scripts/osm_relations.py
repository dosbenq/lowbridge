"""One point for each named OpenStreetMap relation, for the search index and the landmark table.

A relation has no position of its own: many large places (museums, stadiums, university campuses, big parks, airports) are mapped
as one, so a reader of nodes and ways alone does not see them. The point is the relation's label node when it has one, else the
middle of the box of its largest outer way.
"""
import osmium


def _box(way):
    pts = [(n.location.lat, n.location.lon) for n in way.nodes if n.location.valid()]
    if not pts:
        return None
    lats, lons = [p[0] for p in pts], [p[1] for p in pts]
    s, w, n, e = min(lats), min(lons), max(lats), max(lons)
    return (n - s) * (e - w), (s + n) / 2, (w + e) / 2, (s, w, n, e)


def relations(path, wanted, extents=None):
    """[(relation id, tags, lat, lon)] for every relation for which wanted(tags) is true and a position can be found.
    Reads the file twice: the relations and their members first, then the positions of those members.
    extents, a dict when given, gets relation id -> (south, west, north, east) around the outer ways that were found."""
    rels, ways, nodes = [], set(), set()
    for r in osmium.FileProcessor(path, osmium.osm.RELATION):
        tags = dict(r.tags)
        if not wanted(tags):
            continue
        members = [(m.type, m.ref, m.role) for m in r.members]
        label = [ref for t, ref, role in members if t == "n" and role in ("label", "admin_centre")]
        outer = [ref for t, ref, role in members if t == "w" and role != "inner"]
        nodes.update(label)
        if not label:
            nodes.update(ref for t, ref, _ in members if t == "n")
        ways.update(outer)
        rels.append((r.id, tags, label, outer, [ref for t, ref, _ in members if t == "n"]))
    boxes, points = {}, {}
    for o in osmium.FileProcessor(path, osmium.osm.NODE | osmium.osm.WAY).with_locations():
        if o.is_node():
            if o.id in nodes and o.location.valid():
                points[o.id] = (o.location.lat, o.location.lon)
        elif o.id in ways:
            box = _box(o)
            if box:
                boxes[o.id] = box
    out = []
    for rid, tags, label, outer, members in rels:
        at = next((points[n] for n in label if n in points), None)
        found = [boxes[w] for w in outer if w in boxes]
        if found and extents is not None:
            s, w, n, e = zip(*(box[3] for box in found))
            extents[rid] = (min(s), min(w), max(n), max(e))
        if at is None:
            if found:
                at = max(found)[1:3]
            else:
                at = next((points[n] for n in members if n in points), None)
        if at:
            out.append((rid, tags, *at))
    return out
