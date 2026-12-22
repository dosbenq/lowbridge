# NAV-6: guidance quality on US cell routes

Cells `us-20261215-v1` carry no shape or elevation files. This story audits what guidance does on routes planned from them, in six US places, against what the NC region graph gives, and fixes what is fixable in the app and engine guidance layers (not CellDirections routing, NAV-1; not traffic, NAV-2).

## Method

- **Routes:** 16 named routes (513 km) plus 40 short random routes (157 km) in six places, planned by `lowbridge-cells route` on the local copy of the published cells (`auto,end4,pop30`, the app's rule, with `lane_corridors`). 56 routes, 670 km. Chicago (Loop to O'Hare, Lake Shore Drive), Los Angeles (downtown to LAX through the I-110 / I-105 interchange, I-10 / I-405), New York (Times Square to JFK, Brooklyn to the GW Bridge, FiDi to LaGuardia), Dallas (downtown to DFW through the Mixmaster and TX-183, Love Field, Plano), Seattle (downtown to Bellevue, Ballard), rural Montana (Bozeman to Livingston on I-90, Livingston to Gardiner on US-89, Missoula to Seeley Lake). 7 of the 47 random routes had no road within 500 m of a random end point and are not counted.
- **Headless drive** (`app/Guidance/Tests/.../CellRouteAuditTests.swift`, runs only with `NAV6_ROUTES` set, so the routes stay out of the repo): each route goes through the LB-092 `RouteSimulator` with GPS noise (4 m, 3 deg), `RouteTracker`, `OffRouteDetector`, the voice prompter (with the new chaining and reassurance), road warnings and the lane stage planner: 36,208 one-second fixes, 954 spoken prompts.
- **Simulator drive:** the app built for the iPhone 17 simulator (own device, voice muted, `-simDrive 1 -navigate YES`) on cell routes fetched from the public bucket: Chicago, LA, NYC, Montana, and a missed turn. Screenshots in `results/nav/img/`. This covers map matching on the joined graph (`MatchedRouteTracker`), the card, lanes, speed badge and reroute, which the headless drive does not.
- The Mac was heavily loaded (load average 190 to 440) during all of this: timings below are not meaningful, counts are.

## Audit

W works, P partial, M missing, n/a not applicable or not exercised. Numbers are from the 56 routes, before the fixes unless it says after.

| Feature | Chicago | Los Angeles | New York | Dallas | Seattle | Montana | Notes |
|---|---|---|---|---|---|---|---|
| Turn-by-turn text | W | W | W | W | W | W | every route has a full maneuver list; 0 maneuvers went unprompted in the drive |
| Spoken prompts, once only, 3 distances on highways | W | W | W | W | W | W | 954 prompts, 0 repeated; 0 false off-route in 36,208 noisy fixes |
| Chaining close maneuvers ("then") | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | nothing said the next turn before; see Fixes |
| Reassurance on a long leg | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | n/a | P, **fixed** | "Continue on I-495 for 7 miles". Montana's 53 mile leg names the road at its start ("West Park Street"), not US-89 (below) |
| Exit numbers (maneuvers with one / ramp-like maneuvers) | P 2/16 | P 4/13 | P 10/29 | P 2/26 | P 1/9 | P 2/5 | present only where OSM has `junction:ref`; data, not code |
| "toward" and sign refs on ramps | W | W | W | W | W | W | 32 of 36 exits signed, 1 bare "Take the exit" (TX-183) |
| Both directions of one road on a split sign | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | n/a | n/a | "I-105 E / I-105 W" now names the one the route takes |
| Highway shields | P | P | P | P | P | P | the map draws US-style shields (I-678, CA-110, US-89 in the screenshots); the guidance card and spoken text only have the ref text ("I-90 W"), no shield icon |
| Spoken route names | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | n/a | "C A 110", "S R 520", "T X 183" read letter by letter; now "California 110", "State Route 520", "Texas 183" |
| Lane guidance on maneuvers, lane moments | W (19) | W (33) | W (32) | W (32) | W (13) | n/a (0) | rural two-lane roads have no `turn:lanes`, which is right. Lane stage windows in 17 routes |
| Speed limit badge, share of route length with a posted limit | P 50% | P 80% | P 69% | P 75% | P 91% | P 89% | whole set 79%. Blank where no `maxspeed`. After: limit carried over unsigned stretches of the same road (below) |
| Speed limit unit and sign style | W | W | W | W | W | W | mph, US rectangle ("SPEED LIMIT") in the screenshots; country comes from the first cell's `meta.country` |
| Road warnings: signals, stops, rail crossings, calming | W | W | W | W | W | W | 567 signals, 52 stops, 15 rail crossings, 3 calming, 2 give-way in 670 km |
| Road warnings: speed cameras, school zones, hazards | M | M | M | M | M | M | 0 in 670 km: OSM has almost none; data |
| Curve warnings, gradient | M | M | M | M | M | M | need the shape files; free drive only reads them (data list, 1) |
| Map matching on the joined graph | W | W | W | n/a | n/a | W | simulator: followed on the road, matched route tracker, lanes and badge live. Dallas and Seattle not driven in the simulator |
| Reroute after a missed turn | W | n/a | n/a | n/a | n/a | n/a | simulator, Chicago: reroute from the loaded roads in 0.6 s, no network |
| Roundabouts | n/a | n/a | n/a | n/a | W | n/a | only 3 roundabout maneuvers in all 56 routes, all Seattle neighbourhood circles ("take the 2nd exit onto ..."); no real multi-lane roundabout exercised |
| Ramps and merges | W | W | W | P | W | W | Dallas Mixmaster gives 4 keep / fork maneuvers within about 400 m; correct but long, now chained |
| U-turns | n/a | n/a | n/a | W | n/a | P | "Make a U-turn onto N 7th Avenue" is right. The plain tracker stepped back a maneuver for a fix or two around it: 22 events in 11 routes, **fixed to 8 in 1 route** |
| Unnamed turns | P | P | P | P | W | P | 20 turns say only "Turn right" (driveways, parking aisles, terminal roads): data |
| Toll roads | M, **fixed** | M, **fixed** | M, **fixed** | M, **fixed** | n/a | n/a | the engine knew the flag but said nothing; now a route warning per toll road |
| Imperial units everywhere | W | W | W | W | W | W | card, voice and badge; no unit setting exists (not wanted for the US) |
| Free drive (no route) | M | M | M | M | M | M | free drive and the "ahead" feed run on the region graph; with only cells there is no matcher under the car (data list, 2) |

### US-specific cases (US-25)

| Case | Result |
|---|---|
| Jughandle (NJ), Michigan left, continuous-flow intersection | **Not exercised:** none of the six places has one and no reference location was verified. There is no tag for them in the cell format; the engine gives the ramp and turn maneuvers it sees. Needs a real drive list from someone who knows a few (open) |
| Toll plaza | Toll road warning added. "Toll plaza ahead" is not said: no plaza feature in the cells |
| HOV and express lanes | Partial. Dallas TX-183 TEXpress comes through as a road name ("Keep left onto Texas 183 TEXpress") with `toll_road` warnings on the route; no occupancy rule, no lane type in the lane picture |
| Mixmaster, stacked interchange | Works: LA I-110 to I-105 and Dallas I-30 / I-35E give a correct sequence; wording below |

### US-30 alerts (what exists)

Over the limit: the speed turns red, no chime (not done). Cameras: the legality table and the OSM `speed_camera` feed exist, 0 cameras on 670 km of route, so nothing to alert on. School zones only from `maxspeed:conditional`, 0 found. Rail crossings: warnings present (15), no countdown. Weather, emergency vehicles: none. None of this was changed; see "Not done".

## Fixes

| Fix | Where | Before | After |
|---|---|---|---|
| Both directions of a road on a split sign | `Maneuvers.swift` `chooseDirections` | "Take the exit for I-105 E / I-105 W toward Norwalk", "Keep left for I-35E S / I-35E N" | "Take the exit for I-105 W toward Norwalk": the direction of the road the next maneuvers join, else the road once without a direction |
| Exit "1E;1" read as two | `firstExitRef` | "Keep right to take exit 1E;1 for NY-878 E" | "...exit 1E for..." |
| Slight and sharp turns | `instruction` | "Turn slight right onto Sepulveda" | "Bear right onto Sepulveda", "Make a sharp left onto ..." (25 lines of the regression file re-worded; all 50 regression trips match) |
| Spoken state routes | `VoicePrompt.speakable` | "C A 110", "S R 520", "T X 183", "exit 22A-E" | "California 110", "State Route 520", "Texas 183", "exit 22 A through E". North Carolina stays "N C" (LB-028) |
| Chaining | `VoicePrompt.chained`, called in `Routing.speak` | next maneuver never mentioned | "Take the ramp for California 110 south, then keep left for California 110 south". Maneuvers closer than 10 s at the leg's speed (120 to 300 m); never before the arrival |
| Long leg reassurance | `VoicePrompter.reassure`, `VoiceGuide.reassure` | silent for 53 miles | "Continue on I-495 for 7 miles" once, after the maneuver, for legs of 10 km or more; the ref when the road has one |
| Toll roads | `Avoid.swift` `tollWarnings` | nothing | route warning `toll_road`: "This route uses the toll road I-294", once per road, shown in the route sheet; not given when the route avoids tolls (those keep `toll_not_avoided`) |
| Speed limit gaps | `AheadFeed.carried`, `SpeedBadge.inferred`, badge drawn lighter with "EST." | blank | the last posted limit of the same road (same name and class, at most 5 km back) is carried over an unsigned stretch and drawn lighter; accessibility says estimated. Not a state default table: a limit holds until the next sign, so it is not invented |
| Tracker stepping back | `RouteTracker` | 22 one-fix step-backs in 11 of 56 routes (the next maneuver shown for the one just passed) | ties go to the later leg of a U-turn, and a snap back of 15 m or less is held: 8 events in 1 route |

Tests added: voice (state routes, chaining, reassurance, long-leg road), maneuver text (sign directions, exit refs), toll warning, carried limit, U-turn tracker. Guidance package and engine package: see Tests.

**Measured, not measured.** The speed limit gain was not measured as a coverage number: the carried limit is computed on the live horizon, which the headless drive does not run (it needs the joined graph). The unit test shows the rule; the share of route length it fills is open. In the NYC simulator run the badge was blank on I-678 (no earlier limit on that road within 5 km), so some gaps remain.

## Needs new data (prioritised)

1. **Free drive and the "ahead" feed on cells (P1, needs a code change as well as data).** With no region graph there is no matcher under a car that has no route, so no speed badge, no signs, no warnings outside a planned trip. Needs a cell-based matcher: fetch the local cell under the car and the neighbours, join them (the join exists in `CellJoin`), match on it. No format change. Cost: one cell fetch (WW-20: a routed trip fetches a median 23.7 MB; one local cell is at most 5.7 MB) at start and on each tile change. Owner: engine / app, not data. Largest gap found.
2. **Speed limit coverage (P1).** 21% of route length has no posted limit (50% in Chicago). Fix the data: fill by road class and area from the OSM default speed limit rules per state, as an extra edge column `e_sp_inferred` (u8 mph, 0 none) in the cell, so the app can tell posted from inferred. Cost: one byte per edge before xz: 87,092,588 edges, about 87 MB raw, an estimated 10 to 20 MB after xz (xz of a column that is mostly runs; estimate, not measured). Needs a rebuild of all 10,350 cells (8 hours on the Mac, WW-20), which NAV-8's refresh could carry.
3. **Exit numbers (P2).** Illinois (2 of 16 exits), Texas (2 of 26) and Washington (1 of 9) routes show few exit numbers, New York 10 of 29. `junction:ref` is read by the builder (`osm.py`); the gap is in OSM. Options: add the state DOT exit tables (needs a licence check per state) or accept. No format change; cost is the join script and the rebuild.
4. **Shape files: curvature and gradient (P2).** The format already has `.shape.xz` (`curv`, `grad`, `docs/interfaces/graph_cells.md`); US cells have none because elevation was left out of WW-20, and no reader fetches shape files even for NC (WW-6 note). Consumers: curve advisory and hill awareness in the horizon, free drive curve alerts. NC reference: the shape file is 374 KB for a 2.64 MB main file (Durham cell), 14%; by that ratio the US adds about 270 MB to the 1.91 GB (extrapolated, not measured), plus the terrain tiles for the elevation (not measured), plus a reader (`CellStore` fetch on demand) in the engine. P2 because nothing on the route screen needs it.
5. **Speed cameras, school zones, red-light cameras (P2).** 0 in 670 km. A separate source per state (city programs); no cell change if added as an overlay file like the traffic overlay. Licence and legality table first (US-30).
6. **Road name of a long leg (P2).** A turn onto a long highway carries the name at its start ("West Park Street" for the 53 miles of US-89). The fix is in the engine's maneuver builder: take the ref or name that covers most of the leg. No data change. Not done here because it changes maneuver `road` for every region, and the 50 regression trips and the lane code read it.
7. **Jughandles, Michigan lefts, continuous-flow intersections, toll plaza features (P3).** No OSM tag drives them reliably (`turn:lanes` and `junction` cover some). Would need a new edge or node flag and builder rules; start from a list of real intersections to test.

## Not done

- Over-limit chime, school-zone time awareness, camera legality table with citations, rail countdown (US-30): not started.
- US-25 reviewed list of 50 real maneuver cases: the 56 routes (590 maneuvers) were read, not scored by a second reviewer; no jughandle / Michigan left / CFI location was exercised.
- Dallas and Seattle were not driven in the simulator, only headless.
- The speed limit carry rule has no measured coverage number (above).
- Highway shield icons in the card and CarPlay: not done, no asset.
- `MatchedRouteTracker` (the engine matcher the app uses with a graph) was not changed; the tracker fix is for the plain tracker. The simulator showed no stepping back on the three routes watched, which is not a measurement.
- No upload to the bucket, no rebuilt cells.

## Tests

- Guidance package (`app/Guidance`, `swift test`): **196 tests, 0 failures, 4 skipped** (the skips are the audit and the device-only suites), after the last change.
- Engine package: the full suite, **193 tests, 0 failures**, ran before the carried-limit refactor; after it `AheadTests`, `ManeuverTests` and `HorizonProfileTests` (17 tests) pass. The rest of the engine suite was not re-run after that refactor (it touches `Ahead.swift` only).
- `tests/regression/run.py`: all 50 trips match.
- The app target builds for the simulator (`xcodebuild`, run twice, the last after the rebase on NAV-9 was not repeated: the rebase had no conflicts, and `VoiceGuide.swift` was read after it).
- Load: the Mac load average was 190 to 440 for the whole run; tests took 3 to 10 times longer than idle. No test failed on timing.

Screenshots: `img/NAV-6-chicago-i90.png`, `NAV-6-la-interchange.png`, `NAV-6-nyc-jfk.png`, `NAV-6-montana-us89.png`.
