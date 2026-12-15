# Weird-route detectors (LB-193)

`weird_routes.py` checks a route response against the graph (by `route.edge_ids`) for routes no sensible driver would take:

| Detector | Hit when |
|---|---|
| `motorway_hop` | the route leaves a motorway/trunk (not its ramps) and rejoins the same road (shared `ref`) within 2 km of road; the gap is at least 100 m and the rejoin runs 500 m or more, and a dip to a lower class on the same ref is not leaving |
| `u_turn` | a `u_turn` maneuver, or the route drives an edge and then its reverse, more than 50 m after the start |
| `service_edges` | service-road edges away from both ends (a run at the very start or end is a parking aisle and fine) |
| `detour_ratio` | route longer than 3x the straight line, for trips over 1 km straight |
| `banned` | a banned turn, a vehicle-restricted edge (hgv, hazmat, height, width, length, weight, axle load) or a destination-only road used mid-route |

Only unconditional rules count (time windows are not evaluated), so a hit is a real violation. Python rather than Swift: the
response already has `edge_ids`, `tests/graphfile.py` reads the graph independently of the engine (a bug in the engine's graph
code cannot hide a hit), no rebuild to change a threshold, and the unit tests (`tests/test_weird_routes.py`, a hand-built bad
route per detector) run in the Python CI job. The 50 trips add about 1 s.

- CI (swift job): `python3 tests/rq/weird_routes.py --graph tests/regression/durham.graph --trips tests/regression/trips.json --allowlist tests/rq/weird_allowlist.json --options '{"intersection_costs": true}'`
  exits 1 on any hit that is not in `weird_allowlist.json`, and on a **stale** entry: one whose trip was routed in the run and no longer has that hit
  (LB-197), so a fix cannot leave its entry behind. Every allowlist entry carries a reason and is removed by the story that fixes the route.
  CI checks the routes of the turn and intersection cost model (`--options`, merged into every request), the model the quality bar applies to;
  the regression suite (`tests/regression/run.py`) still compares the default model until #198 re-records it.
- Report only, any trip set on the NC graph (`data/m5/north-carolina.graph`, not in CI: 260 MB):
  `python3 tests/rq/weird_routes.py --graph data/m5/north-carolina.graph --trips <trips.json> --report-only --json <out.json>`.
  `trips.json` is a list of `{name, request}`; `--trips` also reads the LB-192 format (`tests/rq/trips500.json` from #192: `{trips, truck_profile}`). `--jobs 4` routes in parallel (the 500 set takes about 15 min on the NC graph).
- `make_sample.py` builds `sample200.json`, the stratified 200-trip NC sample used until that set exists.
