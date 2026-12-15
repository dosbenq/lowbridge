"""Cut a Durham-area graph for the regression suite (LB-057) out of a statewide extract.
  uv run python tests/regression/make_graph.py data/osm/north-carolina-latest.osm.pbf tests/regression/durham.graph
Keeps every way with a node in BBOX (with all its nodes) and every relation whose way/node members are all kept,
writes a temporary pbf, then runs engine.build on it. The committed durham.graph is the result."""
import sys, tempfile, os
sys.path.insert(0, ".")
import osmium
from engine.build import __main__ as build

BBOX = (-79.00, 35.94, -78.84, 36.06)  # lon0, lat0, lon1, lat1: Durham, Duke, I-85/I-40/NC-147 interchanges

src, out = sys.argv[1:3]  # optional 3rd argument: keep the clipped pbf there
inside = lambda n: n.location.valid() and BBOX[0] <= n.location.lon <= BBOX[2] and BBOX[1] <= n.location.lat <= BBOX[3]
nodes, ways, rels = set(), {}, []
for o in osmium.FileProcessor(src):
    if o.is_node():
        if inside(o): nodes.add(o.id)
    elif o.is_way():
        if "highway" in o.tags and any(n.ref in nodes for n in o.nodes): ways[o.id] = [n.ref for n in o.nodes]
    elif o.is_relation() and o.tags.get("type") == "restriction":
        if all(m.type in "nw" and (m.ref in ways if m.type == "w" else True) for m in o.members): rels.append(o.id)
need = {n for refs in ways.values() for n in refs}
rels = set(rels)
tmp = sys.argv[3] if len(sys.argv) > 3 else os.path.join(tempfile.mkdtemp(), "durham.osm.pbf")
hdr = osmium.io.Reader(src).header()
h = osmium.io.Header(); h.set("generator", "lb057"); h.add_box(osmium.osm.Box(osmium.osm.Location(BBOX[0], BBOX[1]), osmium.osm.Location(BBOX[2], BBOX[3])))
h.set("osmosis_replication_timestamp", hdr.get("osmosis_replication_timestamp"))
with osmium.SimpleWriter(tmp, 1 << 24, h) as w:
    for o in osmium.FileProcessor(src):
        if o.is_node() and o.id in need: w.add_node(o)
        elif o.is_way() and o.id in ways: w.add_way(o)
        elif o.is_relation() and o.id in rels: w.add_relation(o)
build.main([tmp, out, "--country", "US"])
