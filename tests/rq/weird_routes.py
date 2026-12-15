"""Weird-route detectors (LB-193): catch routes no sensible driver would take, from a route response plus the graph.

Detectors (each returns a list of Hit; a route with any hit is "weird"):

  motorway_hop      leaves a motorway/trunk and rejoins the same road within 2 km of road
  u_turn            a U-turn (u_turn maneuver, or the route reverses over an edge pair) that is not within 50 m of the start
  service_edges     service-road edges in the middle of the route (only a run of them at the very start or end is fine)
  detour_ratio      route longer than 3x the straight line, for trips whose straight line is over 1 km
  banned            a banned turn (TURN_RESTRICTIONS), a vehicle-restricted edge (hgv ban, height/width/length/weight/axle
                    limit, hazmat) or a destination-only road used in the middle of the route

Why Python reading the graph by edge_ids (not Swift in the engine): the route response already carries `edge_ids`
(route.md 1.6), tests/graphfile.py is an independent reader of the format (so a bug in the engine's own graph code
cannot hide a hit), no Swift rebuild is needed to change a threshold, and the unit tests run in the fast Python CI job.
Cost: one 2.6 MB graph load (about 0.1 s) plus a struct.unpack per route edge, so 50 trips add well under a second
to the regression step; the 260 MB NC graph is read once (CRC check about 0.5 s) and edges are decoded lazily.

Conditional rules (CONDITIONALS: time windows, `restriction:conditional`) are not evaluated: only unconditional bans
and limits count, so a hit is always a real violation, never a time-of-day guess.

CLI (needs a built lowbridge-route):
  python3 tests/rq/weird_routes.py --graph G --trips T.json [--bin B] [--allowlist A.json] [--options JSON] [--report-only] [--json OUT]

`--options '{"intersection_costs": false}'` merges those keys into every request's `options` (the default model has the turn and
intersection costs on since LB-198). With `--allowlist`, the run also fails on a stale entry: one whose trip was routed in
this run but no longer has that detector's hit (the fix landed, so the entry must go); entries for trips not in the run are
ignored, so a report over another trip set never trips on them.
"""
from __future__ import annotations

import argparse
import json
import math
import struct
import subprocess
import sys
from array import array
from bisect import bisect_right
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tests.graphfile import NONE, Graph  # noqa: E402

MOTORWAY, TRUNK, SERVICE = 0, 1, 8
LINK, FERRY, HAS_RESTRICTION = 1 << 1, 1 << 4, 1 << 8

HOP_LIMIT_M = 2000.0          # motorway left and rejoined within this much road
HOP_MIN_GAP_M = 100.0        # a shorter gap is a tagging seam (class or ref change mid-road), not an exit and re-entry
HOP_REJOIN_MIN_M = 500.0     # the stretch after rejoining must be at least this long to count as rejoining
UTURN_START_M = 50.0          # a U-turn this close to the route start is the rerouting case, not weird
DETOUR_RATIO = 3.0
DETOUR_MIN_STRAIGHT_M = 1000.0
DETECTORS = ("motorway_hop", "u_turn", "service_edges", "detour_ratio", "banned")


@dataclass
class Hit:
    detector: str
    detail: str
    edge_index: Optional[int] = None   # position in route.edge_ids, when the hit is on an edge


@dataclass
class Edge:
    """What the detectors need to know about one directed edge."""
    source: int
    target: int
    length_m: float
    road_class: int
    flags: int
    way: int = 0
    ref: str = ""
    name: str = ""
    access: int = 0                    # EDGE_ATTRS access bits
    maxheight_cm: int = 0
    maxwidth_cm: int = 0
    maxlength_cm: int = 0
    maxweight_10kg: int = 0
    maxweight_hgv_10kg: int = 0
    maxaxleload_10kg: int = 0


@dataclass
class Ban:
    seq: Tuple[int, ...]
    applies_to: int = 0     # 0 all motor vehicles, 1 hgv only
    except_: int = 0        # bit 0 hgv
    conditional: bool = False


# ---------------------------------------------------------------- graph views

class GraphView:
    """The two things the detectors ask a graph: `edge(e)` and `bans_from(e)`."""

    def edge(self, e: int) -> Edge:
        raise NotImplementedError

    def bans_from(self, e: int) -> List[Ban]:
        return []


class FileGraph(GraphView):
    """A .graph file read lazily with tests/graphfile.py's section parser (edges decoded on demand)."""

    def __init__(self, path):
        self.g = Graph(str(path))
        self.first = array("I")
        self.first.frombytes(self.g.sec["FWD_FIRST_OUT"][1])
        self._cache: Dict[int, Edge] = {}
        self._bans: Optional[Dict[int, List[Ban]]] = None
        self.m = self.g.m

    def source(self, e: int) -> int:
        return bisect_right(self.first, e) - 1

    def _sec(self, name):
        return self.g.sec[name][1]

    def edge(self, e: int) -> Edge:
        c = self._cache.get(e)
        if c is not None:
            return c
        target, _w, len_dm, _gf, attr, label, _gc, flags, rc, _sp, _res = struct.unpack_from("<IIIIIIHHBBH", self._sec("EDGES"), 32 * e)
        a = struct.unpack_from("<6HHBBIIH6x", self._sec("EDGE_ATTRS"), 32 * attr)
        name_o, ref_o = struct.unpack_from("<II", self._sec("LABELS"), 16 * label)
        way = struct.unpack_from("<Q", self._sec("EDGE_WAY_IDS"), 8 * e)[0]
        c = Edge(self.source(e), target, len_dm / 10.0, rc, flags, way, self.g.string(ref_o) if ref_o else "",
                 self.g.string(name_o) if name_o else "", a[6], a[0], a[1], a[2], a[3], a[4], a[5])
        self._cache[e] = c
        return c

    def bans_from(self, e: int) -> List[Ban]:
        if self._bans is None:
            self._bans = {}
            edges = self._sec("RESTRICTION_EDGES")
            for first, count, applies, exc, cond in struct.iter_unpack("<IBBHI", self._sec("TURN_RESTRICTIONS")):
                seq = struct.unpack_from(f"<{count}I", edges, 4 * first)
                self._bans.setdefault(seq[0], []).append(Ban(seq, applies, exc, cond != NONE))
        return self._bans.get(e, [])


class FakeGraph(GraphView):
    """A hand-built graph for unit tests: edge id -> Edge, plus bans."""

    def __init__(self, edges: Dict[int, Edge], bans: Sequence[Ban] = ()):
        self.edges, self._bans = edges, list(bans)

    def edge(self, e: int) -> Edge:
        return self.edges[e]

    def bans_from(self, e: int) -> List[Ban]:
        return [b for b in self._bans if b.seq[0] == e]


# ---------------------------------------------------------------- helpers

def haversine_m(a: dict, b: dict) -> float:
    p1, p2 = math.radians(a["lat"]), math.radians(b["lat"])
    dl = math.radians(b["lon"] - a["lon"])
    h = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * 6371008.8 * math.asin(math.sqrt(h))


def straight_line_m(request: dict, route: dict) -> float:
    """Origin to destination through the waypoints, as the crow flies; the snapped points when the response has them."""
    pts = [route.get("snapped_origin") or request["origin"]] + list(request.get("waypoints") or []) \
        + [route.get("snapped_destination") or request["destination"]]
    return sum(haversine_m(a, b) for a, b in zip(pts, pts[1:]))


def _refs(e: Edge) -> set:
    toks = {t.strip() for t in e.ref.split(";") if t.strip()}
    return toks or ({e.name} if e.name else set())


def _is_mainline(e: Edge) -> bool:
    return e.road_class in (MOTORWAY, TRUNK) and not e.flags & (LINK | FERRY)


# ---------------------------------------------------------------- detectors

def motorway_hop(route: dict, edges: List[Edge], request: dict) -> List[Hit]:
    runs: List[Tuple[int, int]] = []   # (first, last) edge index of each stretch on a motorway/trunk mainline
    for i, e in enumerate(edges):
        if _is_mainline(e):
            if runs and runs[-1][1] == i - 1:
                runs[-1] = (runs[-1][0], i)
            else:
                runs.append((i, i))
    hits = []
    for (_, a_end), (b_start, b_end) in zip(runs, runs[1:]):
        between = edges[a_end + 1:b_start]
        gap = sum(e.length_m for e in between)
        refs = _refs(edges[a_end])
        # a real exit and re-entry: the same road on both sides, the rejoin is a real stretch (not the middle of an
        # interchange, 500 m), and the road in between is not just the same road at a lower class (a class dip)
        stayed_on_road = all(_refs(e) & refs for e in between)
        rejoined_m = sum(e.length_m for e in edges[b_start:b_end + 1])
        if HOP_MIN_GAP_M <= gap < HOP_LIMIT_M and refs & _refs(edges[b_start]) and not stayed_on_road and rejoined_m >= HOP_REJOIN_MIN_M:
            road = edges[a_end].ref or edges[a_end].name
            hits.append(Hit("motorway_hop", f"left {road} and rejoined it after {gap:.0f} m", a_end + 1))
    return hits


def u_turn(route: dict, edges: List[Edge], request: dict) -> List[Hit]:
    hits = []
    # (a) the engine says U-turn: not within UTURN_START_M of the start
    at = 0.0
    for m in route.get("maneuvers", []):
        at += m.get("distance_before_m", 0.0)
        if (m.get("type") == "u_turn" or m.get("modifier") == "uturn") and at > UTURN_START_M:
            hits.append(Hit("u_turn", f"U-turn maneuver {at:.0f} m into the route ({m.get('instruction', '')})"))
    # (b) the route drives an edge and then its reverse (same two nodes the other way): the graph-level U-turn
    off = route.get("start_offset_m", 0.0)
    pos = -off
    for i in range(len(edges) - 1):
        pos += edges[i].length_m
        a, b = edges[i], edges[i + 1]
        if a.source == b.target and a.target == b.source and pos > UTURN_START_M:
            hits.append(Hit("u_turn", f"reverses over the same road {pos:.0f} m into the route", i + 1))
    return hits


def service_edges(route: dict, edges: List[Edge], request: dict) -> List[Hit]:
    n = len(edges)
    lead = 0
    while lead < n and edges[lead].road_class == SERVICE:
        lead += 1
    tail = 0
    while tail < n - lead and edges[n - 1 - tail].road_class == SERVICE:
        tail += 1
    mid = [i for i in range(lead, n - tail) if edges[i].road_class == SERVICE]
    if not mid:
        return []
    metres = sum(edges[i].length_m for i in mid)
    return [Hit("service_edges", f"{len(mid)} service edge(s), {metres:.0f} m, away from both ends", mid[0])]


def detour_ratio(route: dict, edges: List[Edge], request: dict) -> List[Hit]:
    straight = straight_line_m(request, route)
    dist = route.get("distance_m", 0.0)
    if straight > DETOUR_MIN_STRAIGHT_M and dist > DETOUR_RATIO * straight:
        return [Hit("detour_ratio", f"{dist / 1000:.1f} km of road for {straight / 1000:.1f} km straight ({dist / straight:.1f}x)")]
    return []


def banned(route: dict, edges: List[Edge], request: dict, graph: GraphView, ids: List[int]) -> List[Hit]:
    v = request.get("vehicle")
    hgv = bool(v and v.get("hgv"))
    articulated = bool(v and v.get("articulated"))
    hazmat = bool(v and v.get("hazmat"))
    hits = []
    # banned turns (unconditional only; hgv-only bans need an hgv; `except=hgv` exempts one)
    for i, e in enumerate(ids):
        for ban in graph.bans_from(e):
            if ban.conditional or (ban.applies_to == 1 and not hgv) or (hgv and ban.except_ & 1):
                continue
            if tuple(ids[i:i + len(ban.seq)]) == ban.seq:
                hits.append(Hit("banned", f"banned turn: edges {list(ban.seq)}", i))
    # vehicle limits: same rules as the engine's VehicleFilter, unconditional ones, only when the request has a vehicle
    if v:
        dims = [("height_m", 100.0, "maxheight_cm", False), ("width_m", 100.0, "maxwidth_cm", False),
                ("length_m", 100.0, "maxlength_cm", False), ("weight_kg", 0.1, "maxweight_10kg", False),
                ("weight_kg", 0.1, "maxweight_hgv_10kg", True), ("axle_load_kg", 0.1, "maxaxleload_10kg", False)]
        for i, e in enumerate(edges):
            if not e.flags & HAS_RESTRICTION:
                continue
            why = None
            if hgv and e.access & 1:
                why = "hgv banned"
            elif articulated and e.access & 8:
                why = "articulated trucks banned"
            elif hazmat and e.access & 16:
                why = "hazmat banned"
            else:
                for field_name, scale, attr, hgv_only in dims:
                    lim = getattr(e, attr)
                    if not lim or (hgv_only and not hgv):
                        continue
                    val = v.get(field_name)
                    if val is None:
                        if hgv and field_name != "axle_load_kg":
                            why = f"{attr} {lim} with {field_name} not given"
                    elif val * scale - lim > 1e-6:
                        why = f"{attr} {lim} below vehicle {field_name} {val}"
                    if why:
                        break
            if why:
                hits.append(Hit("banned", f"vehicle-restricted edge {ids[i]} ({e.ref or e.name or 'unnamed'}): {why}", i))
    # destination-only roads: only as a run at the very start or end of the route
    def dest_only(e: Edge) -> bool:
        return bool(e.flags & HAS_RESTRICTION and (e.access & 4 or (hgv and e.access & 2)))
    n = len(edges)
    lead = 0
    while lead < n and dest_only(edges[lead]):
        lead += 1
    tail = 0
    while tail < n - lead and dest_only(edges[n - 1 - tail]):
        tail += 1
    for i in range(lead, n - tail):
        if dest_only(edges[i]):
            hits.append(Hit("banned", f"destination-only edge {ids[i]} ({edges[i].ref or edges[i].name or 'unnamed'}) used mid-route", i))
    return hits


def detect(route: dict, request: dict, graph: GraphView) -> List[Hit]:
    """All detectors over one route object (response["route"]) for its request. No edge_ids: only the response-level ones."""
    ids = route.get("edge_ids")
    if not ids:
        return detour_ratio(route, [], request) + u_turn(route, [], request)
    edges = [graph.edge(e) for e in ids]
    return (motorway_hop(route, edges, request) + u_turn(route, edges, request) + service_edges(route, edges, request)
            + detour_ratio(route, edges, request) + banned(route, edges, request, graph, ids))


# ---------------------------------------------------------------- CLI

def load_trips(path) -> List[dict]:
    """[{name, request}] as in tests/regression/trips.json, or the LB-192 format ({trips: [{id, mode, origin, destination}],
    truck_profile}); there a truck trip gets the file's truck profile and every trip departs at a fixed time."""
    d = json.loads(Path(path).read_text())
    if isinstance(d, list) and (not d or "request" in d[0]):
        return d
    truck = d.get("truck_profile", {}) if isinstance(d, dict) else {}
    out = []
    for t in (d["trips"] if isinstance(d, dict) else d):
        req = {"origin": t["origin"], "destination": t["destination"], "departure_time": "2026-12-16T10:00:00-05:00"}
        if t.get("mode") == "truck":
            req["vehicle"] = truck
        out.append({"name": f"{t['id']} {t.get('stratum', '')} {t.get('mode', 'car')}".strip(), "request": req})
    return out


def run_trips(graph_path: Path, trips: List[dict], exe: str, jobs: int = 1) -> List[dict]:
    g = FileGraph(graph_path)
    from concurrent.futures import ThreadPoolExecutor
    g.bans_from(0)   # build the ban index before the threads start
    with ThreadPoolExecutor(jobs) as pool:   # lowbridge-route is a subprocess, so threads parallelise it; decoding stays serial
        return list(pool.map(lambda t: _one(g, graph_path, t, exe), trips))


def _one(g, graph_path, t, exe):
    p = subprocess.run([exe, "route", str(graph_path), "-"], input=json.dumps(t["request"]), capture_output=True, text=True)
    try:
        resp = json.loads(p.stdout)
    except ValueError:
        resp = {"status": "error", "error": {"code": "unusable_output"}}
    if resp.get("status") != "ok":
        return {"name": t["name"], "status": resp.get("error", {}).get("code", "error"), "hits": []}
    hits = detect(resp["route"], t["request"], g)
    return {"name": t["name"], "status": "ok", "distance_m": round(resp["route"]["distance_m"]),
            "hits": [{"detector": h.detector, "detail": h.detail, "edge_index": h.edge_index} for h in hits]}


def with_options(trips: List[dict], options: Optional[dict]) -> List[dict]:
    """Copies of the trips with `options` merged into each request's options (the trip's own keys win)."""
    if not options:
        return trips
    out = []
    for t in trips:
        req = dict(t["request"])
        req["options"] = {**options, **(req.get("options") or {})}
        out.append({**t, "request": req})
    return out


def check_allowlist(results: List[dict], allow: List[dict]) -> Tuple[List[Tuple[dict, List[dict]]], List[dict]]:
    """Split a run against the allowlist: (trips with hits not on it, with those hits; stale entries). An entry is stale when
    its trip was routed in this run and has no hit of its detector any more."""
    allowed = {(x["trip"], x["detector"]) for x in allow}
    bad = []
    for r in results:
        live = [h for h in r["hits"] if (r["name"], h["detector"]) not in allowed]
        if live:
            bad.append((r, live))
    routed = {r["name"]: {h["detector"] for h in r["hits"]} for r in results if r.get("status") == "ok"}
    stale = [x for x in allow if x["trip"] in routed and x["detector"] not in routed[x["trip"]]]
    return bad, stale


def find_bin(arg: Optional[str]) -> str:
    if arg:
        return arg
    for cfg in ("release", "debug"):
        p = ROOT / "engine/swift/LowbridgeEngine/.build" / cfg / "lowbridge-route"
        if p.exists():
            return str(p)
    sys.exit("lowbridge-route not built: cd engine/swift/LowbridgeEngine && swift build -c release --product lowbridge-route")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--graph", required=True)
    ap.add_argument("--trips", required=True, help="JSON list of {name, request}")
    ap.add_argument("--bin")
    ap.add_argument("--jobs", type=int, default=1, help="routes in parallel (the NC set: 4)")
    ap.add_argument("--allowlist", help='JSON list of {"trip": name, "detector": d, "reason": why}; those hits do not fail the run')
    ap.add_argument("--options", help='JSON object merged into every request\'s options, e.g. \'{"intersection_costs": false}\'')
    ap.add_argument("--report-only", action="store_true", help="print counts, always exit 0")
    ap.add_argument("--json", help="write the full result here")
    a = ap.parse_args(argv)
    trips = with_options(load_trips(a.trips), json.loads(a.options) if a.options else None)
    res = run_trips(Path(a.graph), trips, find_bin(a.bin), a.jobs)
    allow = json.loads(Path(a.allowlist).read_text()) if a.allowlist else []
    bad, stale = check_allowlist(res, allow)
    per = Counter()
    for r in res:
        for d in sorted({h["detector"] for h in r["hits"]}):
            per[d] += 1
    ok = sum(r["status"] == "ok" for r in res)
    print(f"{len(res)} trips, {ok} routed; trips with a hit: " + (", ".join(f"{d} {per[d]}" for d in DETECTORS) or "none")
          + f"; {sum(1 for r in res if r['hits'])} weird trips in all")
    for r, live in bad:
        for h in live:
            print(f"  {r['name']}: {h['detector']}: {h['detail']}")
    if a.json:
        Path(a.json).parent.mkdir(parents=True, exist_ok=True)
        Path(a.json).write_text(json.dumps({"trips": len(res), "routed": ok, "per_detector": dict(per), "results": res}, indent=1))
    for x in stale:
        print(f"  stale allowlist entry: {x['trip']}: {x['detector']} no longer hits; remove it from the allowlist")
    if (bad or stale) and not a.report_only:
        if bad:
            print(f"{len(bad)} trips have un-allowlisted weird-route hits (tests/rq/weird_allowlist.json, with a reason, or fix the route)")
        if stale:
            print(f"{len(stale)} allowlist entries no longer hit: delete them so they cannot hide a regression")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
