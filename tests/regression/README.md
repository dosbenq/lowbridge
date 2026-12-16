# Route and guidance regression suite (LB-057)

Runs on every PR in the `swift` CI job (about 1 minute extra: it builds the CLI, then 50 routes on a 2.6 MB graph).

- `durham.graph`: a committed cut-out of the NC graph, graph format 1.2 (bbox -79.00,35.94,-78.84,36.06: Durham, Duke, NC-147/I-85/I-40 ramps, 35k edges),
  so CI needs no 260 MB download. Rebuilt only when the graph format changes: `uv run python tests/regression/make_graph.py data/osm/north-carolina-latest.osm.pbf tests/regression/durham.graph` (about 8 min; then re-record).
- `trips.json`: 50 trips (28 car, 22 truck: 13 ft box, 4.4 m tall, 4.15 m tractor-trailer, five of them `no_legal_route`). Each has the request and the recorded
  answer: route signature (hash of the polyline at 1 m), distance, duration, warning codes and the maneuver list. Only these are compared, so new response fields do not fail the suite.
- `run.py`: compare (prints which trip, distance/duration deltas and a maneuver diff; exit 1) or `--record`.
- Guidance: `app/Guidance/Tests/LowbridgeGuidanceTests/Drives/` holds 3 GPX drives (missed turn with reroute, clean 25 m/s highway drive,
  truck with one GPS outlier) with the engine routes and expected events (maneuver steps, spoken prompts, off-route/reroute, arrival). `DriveReplayTests` replays them in `swift test`.
  `make_drives.py` regenerates the routes and GPX files (only to add or change a drive).
- Matcher drives (#107): `MatchDrivesTests.testDurhamRegression` runs the noisy drives in `app/scripts/drives` that lie inside the bbox
  (`durham-147`, `chapel-hill-blvd`, `i85-missed-exit-durham`) through the real matcher and tracker on `durham.graph` in `swift test` (about 4 s),
  with accuracy, route-state, false-reroute and detection-delay floors. The drives store true points and bearings, not edge ids, so the correct
  edges are re-derived on this graph. The other drives, and the full NC evaluation, stay opt-in (`LOWBRIDGE_GRAPH`, see `MatchDrivesTests`).

Compare locally: `python3 tests/regression/run.py` and `cd app/Guidance && swift test`.
After an intended change: `tests/regression/rerecord.sh`, review `git diff`, commit it with the change.

**Recorded answers must pass the quality bar** (M8 route quality plan): a re-record is not "whatever the engine says now". For every trip whose
time or route changes, list old and new in the PR and check the new one against OSRM and Valhalla (`scripts/rq/routers.sh`, `scripts/rq/compare.py`;
median time within 10% of the references, no weird-route hit: `python3 tests/rq/weird_routes.py`, see `tests/rq/README.md`) and, when the owner has approved
the calls, TomTom traffic-off numbers (kept as numbers only). A change that moves a trip away from the references is a bug to fix, not to record.

## Data attribution

`durham.graph` is derived from OpenStreetMap data. Contains data © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), available under the ODbL.
