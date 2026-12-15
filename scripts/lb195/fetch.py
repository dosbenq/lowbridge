"""Fetch the flow tiles for the two corridors at z12, z13 and z14 (about 60 API calls), cache them under data/lb195."""
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from graph import Graph  # noqa: E402
import tomtom  # noqa: E402
from trips import route_points, tiles_for  # noqa: E402
import numpy as np  # noqa: E402

CORRIDORS = {
    "city": ((35.99, -78.91), (35.955, -78.899), 1000),  # Guess Rd area to Fayetteville St (regression trip 1)
    "i40": None,
}


def main():
    g = Graph("data/m5/north-carolina.graph")
    csr, order = g.router()
    motor = np.unique(g.src[g.e["rc"] == 0])

    def snap(lat, lon, nodes=None):
        if nodes is None:
            return g.nearest_node(lat, lon)
        d = (g.nlat[nodes] - lat) ** 2 + ((g.nlon[nodes] - lon) * 0.81) ** 2
        return int(nodes[np.argmin(d)])
    city = route_points(g, g.route(csr, order, snap(36.031, -78.91), snap(35.955, -78.899)))
    i40 = route_points(g, g.route(csr, order, snap(35.90, -78.86, motor), snap(35.80, -78.69, motor)))
    plan = {}
    for name, pts, margin in (("city", city, 1000), ("i40", i40, 0)):
        for z in (14, 13, 12):
            plan[f"{name}_z{z}"] = sorted(tiles_for(pts, z, margin if z == 14 or name == "city" else 0))
    json.dump(plan, open("data/lb195/plan.json", "w"))
    todo = {(z, x, y) for k, v in plan.items() for z in [int(k.split("_z")[1])] for x, y in v}
    print(len(todo), "unique tiles; calls so far", tomtom.calls_used(), flush=True)
    if "--dry" in sys.argv:
        return
    for z, x, y in sorted(todo):
        if not (tomtom.TILES / f"{z}_{x}_{y}.mvt").exists():
            tomtom.fetch(z, x, y)
            time.sleep(0.25)
    print("calls used", tomtom.calls_used())


main()
