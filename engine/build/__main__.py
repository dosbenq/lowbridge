"""uv run python -m engine.build data/<region>.osm.pbf data/<region>.graph"""
import argparse
import hashlib
import json
import os
import resource
import time
from datetime import datetime, timezone

from . import graph, osm, restrict, write


def main(argv=None):
    ap = argparse.ArgumentParser(prog="engine.build", description="OSM extract -> .graph (docs/interfaces/graph.md)")
    ap.add_argument("pbf")
    ap.add_argument("out")
    ap.add_argument("--timezone", default="America/New_York", help="IANA zone of the region (conditional times)")
    ap.add_argument("--bare-speed", choices=["mph", "kmh"], default="mph",
                    help="unit of unitless maxspeed values (US extracts: mph)")
    a = ap.parse_args(argv)
    t0 = time.perf_counter()
    raw = osm.read(a.pbf, a.bare_speed == "mph")
    t1 = time.perf_counter()
    g = graph.assemble(raw)
    t2 = time.perf_counter()
    restr, rst = restrict.resolve(raw, g)
    md5 = hashlib.md5(open(a.pbf, "rb").read()).hexdigest() if os.path.getsize(a.pbf) < 2**31 else None
    meta = dict(
        region=os.path.basename(a.out).removesuffix(".graph"), source=os.path.basename(a.pbf), source_md5=md5,
        osm_timestamp=raw.timestamp, built_at=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        builder="engine.build 0.1.0", timezones=[a.timezone],
        default_speeds_kmh={k: round(v * 1.609344) for k, v in osm.DEFAULT_MPH.items()})
    raw.cnt.update({f"restrictions_{k}": v for k, v in rst.items()})
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    size = write.write(a.out, raw, g, restr, meta)
    t3 = time.perf_counter()
    stats = dict(g.stats, nodes=g.n, edges=g.m, turn_restrictions=len(restr), attr_records=len(raw.attrs.items),
                 label_records=len(raw.labels.items), geometry_points=len(g.geom), file_bytes=size,
                 read_s=round(t1 - t0, 1), assemble_s=round(t2 - t1, 1), write_s=round(t3 - t2, 1),
                 total_s=round(t3 - t0, 1), peak_rss_mb=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20),
                 counts=dict(raw.cnt))
    print(json.dumps(stats, indent=1))
    return stats


if __name__ == "__main__":
    main()
