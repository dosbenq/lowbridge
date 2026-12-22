# NAV-7: US-wide route correctness harness

**Done: the harness, the seeded 1,372-trip set (51 states) and a first run of 489 of them. The rest of the set is one resumable command away; it was not run because the Mac was at load 400 to 950 for the whole session.**
No TomTom was called. Nothing was uploaded.

- **One command, resumable:** `uv run --with pmtiles --with osmium --with numpy python scripts/nav/us_sanity.py all` (steps `mirror`, `pool`, `trips`, `run`, `check`, `report` run alone too). Second router: `scripts/nav/valhalla_xcheck.py`. Tests: `tests/nav/test_us_sanity.py` (24, green).
- **Cells tested:** the published `cells/us-20261215-v1` (10,350 cells, read from the public address, every cell checked against the sha256 of the published `cells.json`), through `lowbridge-cells batch` (a new subcommand: one JSON line a trip with the route's edges as way id and node ids, warnings, road features, stats), corridor rule `auto,end4,pop30`, which is what the app ships (`CellDirections.config`). It had not been run on the US cells before.
- **Failure rate, measured:** of 479 trips that should route (489 run, minus 10 that should have no connection), **415 routed, 6 returned an error that is not a timeout (1.3%), 58 hit the 7 minute limit on a loaded Mac (12%, 42 of them over 400 km as the crow flies), and 0 routes violated a restriction.** Detail below. Of the 489 routes, none is confirmed wrong by a wider corridor or by Valhalla; the 6 errors are filed as issues #339, #340, #341 (3 issues, 4 + 1 + 1 trips).

## The trip set (`scripts/nav/us_trips.json`, seed 7007, committed)

Sampled from the state extracts the cells were built from (`data/ww20/filt`), so every end is on a road, has a state, and is in the national road component or a known Alaska or Hawaii component (from the WW-20 `scc` table). Every trip carries `expect: route` or `no_connection`, from whether its two ends are in the same component. The script refuses to write a set with fewer than 1,000 trips or a state with fewer than 6 trip ends.

| Stratum | Trips | Run | How the ends are chosen |
|---|---|---|---|
| state (coverage: six trips from each state, 3 to 450 km) | 296 | 113 | random road nodes of the state |
| metro-to-metro (20 named metros) | 130 | 39 | within 25 km of the centre, 100 to 1,300 km apart |
| metro-local | 80 | 31 | inside one metro |
| toll-corridor (NY-Boston, NY-Philadelphia, NY-DC, Chicago-Detroit, Orlando-Miami, ...) | 50 | 17 | metro pairs |
| rural | 138 | 48 | 15 to 220 km, more than 60 km from any named metro |
| cross-state | 140 | 48 | different states, 30 to 700 km |
| border towns | 140 | 46 | ends in different states, 1.5 to 30 km apart |
| tile-seam (zoom-6 build blocks) | 60 | 25 | both ends within 3 km of a block edge, in neighbouring blocks |
| ferry | 31 | 14 | the two ends of an OSM car ferry way |
| ak-hi (inside an island or Alaska's road system) | 90 | 35 | |
| ak-hi-noroad (no connection: Hawaiian islands, Alaska to the lower 48) | 22 | 10 | |
| mountain (8 boxes: Rockies, Sierra, Cascades, Appalachians, Wasatch, ...) | 72 | 27 | |
| truck-lowbridge (next to a way with a posted height or weight limit the truck breaks, 5 to 25 km each side, opposite directions) | 70 | 18 | from OSM `maxheight`/`maxweight` in the data, not from memory |
| truck-lowbridge-car (the same trips as a car) | 23 | 8 | |
| truck-highway | 30 | 10 | 80 to 600 km, primary to tertiary roads |

The run order is a fixed shuffle, so the 489 are a random sample of the set (all 51 states, at least 3 trip ends each, every stratum). The truck is the 5-axle tractor-trailer of LB-192: 4.11 m, 2.59 m, 21.9 m, 36,287 kg, 9,070 kg axle load.

## What is checked, and how (`check`)

Independent where it can be: restrictions are checked against a table read from the OSM extracts (`pool` step), joined to the route by way id, not against the engine's own labels.

| Check | Result on the 489 |
|---|---|
| no route where one should exist | 6 (state-011, state-177, truck-highway-008, truck-lowbridge-007/040/068) |
| process crash | 0 |
| timeout at 7 min (`TRIP_TIMEOUT_S`, Mac at load 400 to 950) | 58 (60 rows; 29 metro-to-metro, 15 cross-state, 7 toll corridor, 5 state, 2 no-connection, 2 truck) |
| expected no connection, but a route came back | 0 of 10 |
| route ends more than 600 m from the requested point | 0 |
| a way forbidden for the vehicle on the route (`hgv=no`, `maxheight`, `maxweight`, `maxweight:hgv`, `maxwidth`, `maxlength`, `maxaxleload`, `access`/`motor_vehicle` no or private; first and last 300 m exempt) | **0** |
| engine's own road-feature limits that the vehicle breaks | 0 |
| truck-lowbridge trips that drive the seeded restricted way | **0 of 14** routed (the 8 car twins are 8 of 8 routed) |
| a road driven twice | 0 |
| U-turn as a way and its reverse, in the middle of a route | 2 (below) |
| `u_turn` maneuver | 9 routes (1 each) |
| service road in the middle of a route | 7 routes (below) |
| detour: route over 2x the straight line, straight line over 3 km | 13 (+ 0 with a ferry) |
| average speed under 18 km/h or over 125 km/h | 0 |
| forward and reverse of 71 tile-seam and border trips differ by more than 15% | 3 of 71 (median ratio 1.02, p90 1.05) |
| a ferry on the route | 14 routes |

**Triage by a wider corridor** (`auto,end8,buf10`, rerun of flagged trips, 22 trips): 17 gave the same route quality (all detours, both seam asymmetries and the two U-turns), 5 gave the same error (the no-route trips). **0 corridor artifacts**: no flagged trip is better with a corridor that is far wider than the shipped one. Of the 13 detours (2.0 to 4.0 times the straight line, 4 to 79 km straight), the ones looked at are a river or an inlet with a bridge far away, a one-way pair, and mountain roads; none is a loop. They are flagged, not confirmed wrong.

**Seams.** 71 forward and reverse pairs on tile-seam and border trips (the build blocks of WW-20 and the state lines): 71 of 71 route both ways, none is lost at a seam. Three differ by more than 15% in time (`tile-seam-009` 14.5 and 8.3 min, `tile-seam-034` 21.1 and 14.7, `border-012` 27.3 and 31.7); all three give the same with a wide corridor, so it is the road network (one-ways, 4 km trips), not the corridor.

**The 7 service-road and 2 U-turn flags** are at the ends of long trips (an end point in a parking area or a ramp complex, e.g. `state-017`, Arizona to New Mexico, 460 km, at 1.7 km before the end) or a ferry terminal spur (`ferry-007`, Bainbridge ferry, 13.9 km in). They are not a route that goes the wrong way.

## The 6 trips with no route (3 issues)

| Trip | Straight line | What | Issue |
|---|---|---|---|
| state-011, Anchorage to Kodiak | 380 km | `not connected` with the shipped and the wide corridor. The two are connected through the Homer ferry; the cell router stops widening when no route is found and only expands over border edges when one is. | [#339](https://github.com/dosbenq/lowbridge/issues/339) |
| truck-highway-008 Albuquerque to Denver, truck-lowbridge-007 (PA), -040 (KY), -068 (WI) | 30 to 600 km | `no_legal_route: every route breaks this vehicle's limits`; the car routes. For 008 the car route passes ways tagged `maxweight:hgv=5 st` on motorway class roads | [#340](https://github.com/dosbenq/lowbridge/issues/340) |
| state-177, New Jersey | 12 km | `no_legal_route: every route passes through a destination-only road`; Valhalla routes it | [#341](https://github.com/dosbenq/lowbridge/issues/341) |

## Second router: Valhalla on the same data (`valhalla_xcheck.py`)

No Docker (as LB-192). `pyvalhalla` 3.9.3, `auto` costing (`truck` for the 10 truck trips), tiles built from the same filtered state extracts of 2026-12-15, merged, for three multi-state regions: New England (CT RI MA NH VT), Mid-Atlantic (NJ DE MD DC VA WV) and the Pacific Northwest (WA OR ID). 102 trips (34 a region, 92 car, 10 truck), cells routed with the same rule as the main run. Per trip: [NAV-7-xcheck.csv](NAV-7-xcheck.csv).

| | Trips | Both route | Valhalla only | Lowbridge only |
|---|---|---|---|---|
| all | 102 | 99 | 3 (state-177 above, and 2 that timed out on the loaded Mac) | 0 |

| Ratio Lowbridge / Valhalla | p10 | median | p90 |
|---|---|---|---|
| time | 0.935 | **0.999** | 1.031 |
| distance | 0.889 | 0.998 | 1.011 |
| share of Lowbridge's route within 15 m of Valhalla's | 0.28 | 0.94 | 1.00 |

68 of 99 share at least 80% of their length. **One trip differs by the LB-192 rule** (overlap under 60% and time more than 20% off): `state-265` (19 km, Lowbridge 22% faster). Others with low overlap have the same time: parallel roads, and the Bainbridge to Seattle trip (`metro-local-038`: Lowbridge drives round by road, 80 min, 110.8 km; Valhalla takes the ferry, 60 km, about 75 min; Lowbridge's 20 min boarding wait, LB-101, is the difference). Median time ratio 1.00 here against LB-192's NC offsets is because both use posted or class speeds without traffic.

## Cost of a trip on the published cells (the app's rule, on a loaded Mac)

Routed trips (415): median **34 s**, p95 292 s, max 414 s; fetched 7.0 MB median, 40 MB p95, 77 MB max; peak memory 168 MB median, 646 MB p95, 1.06 GB max. Trips under 150 km: median 17 s, p95 114 s. Load was 400 to 950 the whole time, so the times say little; **memory and bytes do not depend on load.** The one timeout trip run again with 30 minutes (`metro-to-metro-053`, Philadelphia to Detroit, 971 km): routed, 1,575 s on the loaded Mac, 98 MB of cells, 4 hw + 89 local cells, 1.02 GB. Long metro trips are NAV-1's, not routing correctness.

## What is NOT done

- **883 of the 1,372 trips were not run** (489 were). The sample is random across strata, but metro-to-metro (39 of 130) and cross-state are thin, and 29 of 39 metro-to-metro trips timed out on the loaded Mac. `us_sanity.py run` continues from where it stopped; `check` and `report` then give the full numbers.
- **The 58 timeouts are not classified as correct or wrong** (only `metro-to-metro-053` was run again). A timeout at 7 min under load 400 is a long dense trip, not a detected wrong route.
- **The connectivity table is not loaded by the CLI** (the app loads it). The 10 expected-no-connection trips returned errors after 20 s to 7 min and up to 1.5 GB (`no_connection_slow`, WW-20 item 6); the app answers those before fetching, with a table for the US set that was not tested here.
- Limits the independent check cannot see: restrictions on nodes (`barrier=height_restrictor`), conditional limits, and `access` tags on relations. The table holds 133,513 restricted ways from the extracts.
- The triage by wider corridor covered 22 of 104 flagged trips (the non-timeout ones, in order); there is no run against a whole-graph build (the WW-20 gate did that for three region pairs: 80 of 81 the same) because the whole graphs of the gate are not kept; Valhalla replaces it for the 102 trips.
- The trips are sampled from a 2026-12-15 extract; roads closed since then, tolls, time of day and real traffic are not tested. The app's pass bars against TomTom (US-13) need the TomTom budget of NAV-3 and are not part of this story.
- The sampler can put an end on an `access=destination` way (not excluded), which may be the cause of #341.
- The weird-route detectors of LB-193 (`tests/rq/weird_routes.py`) need a `.graph`; the cells have none, so the detectors here (U-turn as way and reverse, repeated edge, service road, detour ratio, banned way by OSM tags) are a port, written against edge keys. Moving them into CI needs a small US cell fixture.

## Reproduce

```
(cd engine/swift/LowbridgeEngine && swift build -c release --product lowbridge-cells)
uv run --with pmtiles --with osmium --with numpy python scripts/nav/us_sanity.py all --jobs 3    # mirror, pool, trips, run, check, report
uv run --with pyvalhalla==3.9.3 --with osmium --with numpy --with shapely --with pyproj --with pmtiles python scripts/nav/valhalla_xcheck.py
uv run --with pytest --with numpy python -m pytest tests/nav
```

`pool` needs the WW-20 filtered extracts and `scc` table (`data/ww20/filt`, `data/ww20/scc`; `--filt`, `--scc`). Work files are in `data/nav7` (mirror of the cells 1.9 GB, unpacked cells 1.9 GB, pools, results, Valhalla tiles).
