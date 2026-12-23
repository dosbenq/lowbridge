# NAV-1: long US trips from graph cells (US-11)

**Done: trips of any length in the lower 48 plan from graph cells in well under 1 GB (engine on the Mac), with the route the whole road graph gives. Not checked on a phone, and the first route on a cold cache is not fast enough yet.**

- **24 of 24 long trips are the same as a whole-graph reference** (travel time, line, instructions, lanes, warnings), among them Seattle to Miami, New York to Los Angeles, Chicago to Denver and Durham to Boston.
- **148 of 148 North Carolina trips of 100 km and more are the same as on all NC roads** (the NC cells joined by `whole_from_cells.py`, which gives the original NC graph's routes on 50 of 50 trips) (all such trips in `tests/rq/trips500.json`, 22 with the truck profile).
- **Peak memory of the engine: 350 to 549 MB for Seattle to Miami** (2,707 MB before), 338 to 490 MB for New York to Los Angeles (2,622 MB); the largest of the 24 is 532 MB on the final code (564 MB in an earlier run). These are Mac runs with malloc set up as on iOS; see "Memory" for what the Mac's default gives.
- **With avoided roads or stops: 22 of 25 the same.** The other three avoid highways and are 0.03 to 0.7 % slower. A cap on loaded roads keeps such trips under 600 MB, and the route says when it was needed.
- The 400 km limit is lifted when the highway skeleton is in the app. It still refuses a longer trip that the new loop does not take (no highway between two stops), which would hold every road in memory.
- **Not met:** US-11 also asks for first guidance in under 10 s on LTE with a cold cache. A coast-to-coast trip reads about 160 MB before it answers.

## What was open, and what already was not

WW-20's list was partly done before this story: the time zones of the cells are merged and `conds.tz` remapped (#312), "no road connection" is said before anything is downloaded (#311),
and part of the memory work is in (#313). #314 had tried picking `hw` cells along a straight corridor and lost faster routes with it. Left were the memory of a long trip (New York to Los Angeles: 4.3 GB, hence the 400 km limit of #315),
the highway cells it loads, and any check of a long trip against a whole graph.

## What changed

- **Highway skeleton** (`CellSkeleton.swift`, `MapAssets/us-highways.lbsk.xz`, 2.7 MB in the app): the national motorway, trunk and primary network with chains drawn as single edges, 487,478 nodes and 843,522 edges.
  It gives the least highway time from the start and to the end at every junction. Only highway cells that a route no slower than the one found could use are fetched. This is a bound, not a width around a line.
- **Joins thinned by a time bound** (`CellBound.swift`, `CellThin.swift`): once a first route is found, two plain searches over times only tell which roads can be on a route as fast. The others are left out while a cell is decoded.
  Everything within 10 km of a stop and next to the route stays, so junction costs on the answer are exact.
- **The loop** (`CellLongTrip.swift`): route, bound, fetch the cells a route that fast could pass through, route again, until the bound holds and the route lies wholly on ground read in full. Used from 100 km, when the skeleton is there.
- **Decoded cells were never really memory-mapped.** `CellFile` copied each mapped cell back onto the heap (276 blocks, 551 MB, on Seattle to Miami). Fixed; short trips gain too.
- Cells are decoded on up to four threads, and a long trip fetches 12 cells at a time instead of holding a whole round compressed in memory.
- "Within 30 km of the route" used the longitude scale of the route's first point for the whole route: on Miami to Seattle the 30 km were 22 km at the far end. Fixed.
- The 400 km limit now applies only to the ordinary loop: without the skeleton, or for a trip the new loop does not take.
- The monthly refresh has a `highways` stage that makes the skeleton. A build that reads a newer cell set than its skeleton allows 5 % more time when it picks highways.

The method is in `docs/interfaces/graph_cells.md`, "Long trips".

## The reference

An engine over the whole lower 48 does not fit this Mac next to its other work: an attempt grew past 5.5 GB and was gone before its first answer. So the reference is made in three steps, none of which uses the corridor or the thinning:

1. `scripts/ww/whole_from_cells.py` joins **every local cell of the lower 48** (9,043 cells) into one `.graph`: 6.8 GB, all 439,953 turn restrictions resolved. It is a joiner of its own (numpy), not the engine's.
   On the North Carolina cells it gives the node, edge and restriction counts of the graph they were cut from, and the same routes on 50 of 50 trips.
2. `lowbridge-cells bound` runs a plain Dijkstra from both ends over that file, read in place. The engine never charges a road less than its `weight_ms`, so a road with *time from the start + its time + time to the end* above the time of the route from cells
   is on no route as fast. A cell with no road under that bound, and none that a junction of such a road leads to, cannot change the answer and is left out.
3. The engine routes on **every road of every cell that is left**, joined unfiltered.

So the reference is the best route over all roads of the 48 states and DC, for every trip, whatever states it crosses. Alaska and Hawaii are not in it (no road leads there).

## Long trips against the reference

24 trips, chosen before the first run (`tests/nav/long-trips.json`): the four named in the story, three of them both ways, 16 more, four with the truck profile, two between small towns. Departure 2026-12-16 10:00 New York time.
"Same" is travel time, distance, every point of the line, every instruction with its distance and lanes, and every warning.

| Trip | Route | Result | Peak memory | Read | Rounds |
|---|---|---|---|---|---|
| bangor-jacksonville | 2,224 km, 21.2 h | same | 266 MB | 141 MB | 2 |
| boston-dc | 703 km, 7.4 h | same | 242 MB | 90 MB | 2 |
| boston-durham | 1,130 km, 11.3 h | same | 213 MB | 115 MB | 2 |
| chicago-denver | 1,613 km, 14.2 h | same | 116 MB | 44 MB | 2 |
| chicago-la-truck | 3,244 km, 28.3 h | same | 219 MB | 85 MB | 2 |
| cleveland-atlanta-truck | 1,151 km, 10.7 h | same | 258 MB | 89 MB | 2 |
| dallas-minneapolis | 1,512 km, 13.8 h | same | 168 MB | 61 MB | 3 |
| detroit-dallas-truck | 1,894 km, 16.9 h | same | 183 MB | 82 MB | 2 |
| durham-boston | 1,117 km, 11.3 h | same | 214 MB | 115 MB | 2 |
| elpaso-billings | 2,033 km, 17.2 h | same | 107 MB | 33 MB | 2 |
| ely-moab | 613 km, 5.8 h | same | 41 MB | 2 MB | 3 |
| la-ny | 4,493 km, 39.8 h | same | 307 MB | 157 MB | 2 |
| la-sf | 615 km, 5.7 h | same | 120 MB | 34 MB | 2 |
| marfa-hazard | 2,328 km, 21.0 h | same | 532 MB | 103 MB | 3 |
| miami-denver | 3,327 km, 29.8 h | same | 342 MB | 146 MB | 2 |
| miami-seattle | 5,313 km, 47.0 h | same | 387 MB | 170 MB | 3 |
| newyork-neworleans | 2,107 km, 19.5 h | same | 252 MB | 130 MB | 2 |
| ny-la | 4,492 km, 39.7 h | same | 307 MB | 157 MB | 2 |
| portland-kansascity-truck | 2,895 km, 24.6 h | same | 130 MB | 43 MB | 2 |
| rapidcity-memphis | 1,859 km, 16.7 h | same | 119 MB | 43 MB | 3 |
| saltlake-phoenix | 1,066 km, 10.0 h | same | 87 MB | 26 MB | 3 |
| seattle-atlanta | 4,239 km, 37.3 h | same | 250 MB | 122 MB | 3 |
| seattle-miami | 5,305 km, 47.0 h | same | 413 MB | 170 MB | 3 |
| sf-chicago | 3,431 km, 29.4 h | same | 169 MB | 79 MB | 2 |

**24 of 24 the same; largest peak 532 MB**, on the final code. Each trip ran in a process of its own. References are from the engine on main of 2026-12-23.

Per trip, with read, decode, join and route times: [NAV-1-trips.csv](NAV-1-trips.csv).

## Regional trips

The first version kept roads by class (secondary and up) away from the route. It passed the interstate trips it was tried on and failed here: of the first 10 North Carolina trips of 100 km and more, 4 came out 53 to 467 s slower, because the best way used
tertiary roads. The time bound replaced it. With the final settings, against that NC graph: **148 of 148 the same**, median 15.4 MB read, at most 54.2 MB. The skeleton is the national one, so this also covers a skeleton that was not made from the cell set in use.

## Reroutes on the loaded roads

The same 148 trips, each rerouted from 300 m beside the point a third of the way along, against the NC graph from the same point: **145 the same**, 2 refused by both (no legal route for the truck), and 1 (a truck trip) on the same roads with a time 6.7 s too short in 1 h 43 min.
130 were answered on the loaded roads; 18 had to plan again. The short time comes from the edge of the ground read in full: a small road there can miss part of the junction density its urban slowdown depends on. Asking for a wider margin would send most
reroutes to the network, so it stays.

## Alternatives and live traffic (NAV-2)

The router's main graph now leaves out the roads alternatives need, so NAV-2's wider join (every road of the route's cells, and the `mid` cells of the box) still makes them. `lowbridge-cells nav2`, before and with `long100`: the same alternatives (Chicago to Milwaukee 2, +3.3 and +24.2 min;
Seattle to Portland 1, +8.8 min), the same routes under its made-up jam and closure. In the app, Chicago to Milwaukee shows its 2 alternatives.

**Over 400 km there are no alternatives**: that join would hold every road of hundreds of cells. On such a trip live traffic is used only while the best route under it stays on the ground around the planned route; otherwise the plan keeps typical speeds.

## Avoided roads, ferries and stops

25 more trips (`tests/nav/long-trips-options.json`, chosen before they were run), against a reference made the same way, with avoided roads at the price the search charges for them: **22 of 25 the same route and time.** Without the cap on roads (next section) it was 23.

| Trip | Route | Against the reference | Peak memory | Read |
|---|---|---|---|---|
| all-ny-chicago | 1,307 km, 17.6 h | same route, with the warning of the cap | 555 MB | 256 MB |
| ferry-atlanticcity-oceancity | 292 km, 3.4 h | same | 84 MB | 27 MB |
| ferry-galveston-lakecharles | 264 km, 2.5 h | same | 71 MB | 10 MB |
| ferry-milwaukee-grandrapids | 434 km, 4.2 h | same | 108 MB | 33 MB |
| ferry-seattle-forks | 312 km, 3.6 h | same | 69 MB | 17 MB |
| highways-atlanta-nashville | 411 km, 5.6 h | same | 150 MB | 47 MB |
| highways-chicago-minneapolis | 685 km, 8.8 h | same | 431 MB | 75 MB |
| highways-durham-boston | 1,205 km, 16.5 h | 20 s slower (0.03 %) | 597 MB | 263 MB |
| highways-la-sf | 712 km, 9.3 h | 234 s slower (0.70 %) | 138 MB | 37 MB |
| noferry-atlanticcity-oceancity | 292 km, 3.4 h | same | 84 MB | 27 MB |
| noferry-galveston-lakecharles | 264 km, 2.5 h | same | 69 MB | 10 MB |
| noferry-milwaukee-grandrapids | 434 km, 4.2 h | same | 109 MB | 33 MB |
| noferry-seattle-forks | 312 km, 3.6 h | same | 69 MB | 14 MB |
| stops-atlanta-stlouis-kc-truck | 1,298 km, 12.1 h | same | 165 MB | 72 MB |
| stops-durham-dc-ny-boston | 1,122 km, 11.5 h | same | 222 MB | 113 MB |
| stops-la-vegas-slc-denver | 1,943 km, 16.9 h | same | 178 MB | 59 MB |
| stops-ny-pittsburgh-chicago-tolls | 1,391 km, 14.3 h | same | 429 MB | 140 MB |
| stops-seattle-chicago-miami | 5,508 km, 48.9 h | same | 351 MB | 168 MB |
| stops-sf-la-phoenix-highways | 1,443 km, 17.9 h | 208 s slower (0.32 %) | 214 MB | 66 MB |
| tolls-boston-dc | 735 km, 8.4 h | same | 328 MB | 112 MB |
| tolls-chicago-cleveland-truck | 572 km, 6.4 h | same | 146 MB | 57 MB |
| tolls-dallas-houston | 385 km, 3.4 h | same | 124 MB | 27 MB |
| tolls-miami-orlando | 393 km, 3.9 h | same | 111 MB | 30 MB |
| tolls-ny-chicago | 1,315 km, 12.8 h | same | 194 MB | 84 MB |
| tolls-ny-la | 4,520 km, 40.7 h | same | 425 MB | 186 MB |

- Durham to Boston avoiding highways is 20 s longer because of the cap.
- **The other two avoid highways between Los Angeles and San Francisco**, and are 0.7 % and 0.3 % slower. For the first, the better way crosses three neighbouring cells on local mountain roads (Lake Hughes and Pine Canyon Roads); the rule that fetches cells looks at one unloaded cell at a time.
  The second passes the same place; its cause was not looked at separately.
- **None of the four "ferry" pairs boards a ferry**: with and without "avoid ferries" they drive round. Two island trips do (Seattle to Friday Harbor, Raleigh to Ocracoke): both the same as the reference.
- Boston to Edgartown (Martha's Vineyard) has "no road nearby", with this planner and with the ordinary one.

## The cap on roads

The time bound alone can keep too many roads when highways are avoided: many ways over country roads take nearly the same time. Durham to Boston kept 10.6 million and peaked at 2,302 MB. Now:

- **Over 3.5 million roads** the smallest classes are left out in the middle of the trip (service roads first; never primary and up, ferries, or the ground near the stops and the route), and the route carries a warning that a quicker way on smaller roads may exist.
- **Still over 4.5 million with only primary roads and up:** the trip is refused with a message to allow highways or plan shorter parts.
- The fallback after "no route" no longer takes every road of every cell when that is over the cap.

Durham to Boston avoiding highways: **597 MB (574 with little else running), 20 s longer than the reference in 16.5 h, with the warning.** New York to Chicago avoiding everything also went over the cap: 555 MB, the same route. The refusal has a unit test; no real trip reached it.

An intermediate version peaked at 862 MB on this trip. The peak was in joining the cells, which held every cell's arrays until the last road was written; they now go cell by cell. That lowers the peak of every join, and the routes are the same down to the edge ids on the two trips compared.

**Is it safe on a phone?** The whole app in the simulator, map included, peaks at **669 MB** planning that trip with nothing cached (626 MB from disk). That is under the 1 GB of this story, so the cap was not lowered: Marfa to Hazard, an ordinary trip, needs 3.45 million roads to be sure of its route. **No iPhone has run it**, and Apple does not
publish the limit at which iOS stops an app, so it is expected to be safe, not shown to be.

## Memory

Peak memory footprint of `lowbridge-cells`, one fresh process per trip, cells and joined graph mapped from files as in the app:

| Trip | Before, iOS malloc | Now, iOS malloc | Before, Mac default | Now, Mac default |
|---|---|---|---|---|
| Seattle to Miami | 2,707 MB | 350 to 549 MB | not measured | 764 to 1,422 MB |
| New York to Los Angeles | 2,622 MB | 338 to 490 MB | 4,072 MB | not measured |
| Durham to Boston | 2,286 MB | 220 to 268 MB | 2,835 MB | not measured |
| Chicago to Denver | 835 MB | 120 to 135 MB | 1,540 MB | not measured |

The same trip varies from run to run by up to 200 MB.

**Why two settings.** On macOS, malloc keeps large freed blocks and they still count against the process; `malloc_zone_pressure_relief` gave none of them back in a small test (391 MB before, 391 MB after). Apple's published libmalloc source compiles that cache for macOS only
(`CONFIG_LARGE_CACHE` in `platform.h`), so `MallocLargeCache=0` is the closer picture of a phone. On a Mac with the default setting a coast-to-coast trip can still go over 1 GB. **The phone itself was not measured.**

**In the app, on a simulator** (iPhone 17 Pro, iOS 27.2, Release, cells from the public bucket, `CellBench`, all trips in one launch, footprint of the whole app). The simulator's malloc has no such cache either, by the same source file.

| Trip | Peak, nothing cached | Peak, cells on disk | Peak, cells decoded | Downloaded |
|---|---|---|---|---|
| Seattle to Miami | 493 MB | 670 MB | 651 MB | 170 MB |
| New York to Los Angeles | 519 MB | 628 MB | 488 MB | 157 MB |
| Durham to Boston | 370 MB | 407 MB | 417 MB | 115 MB |
| Chicago to Denver | 279 MB | 310 MB | 297 MB | 44 MB |

Travel times are the reference's to the millisecond. Through Directions itself (`-route`), New York to Los Angeles plans with instructions and lanes, and Seattle to Anchorage is refused in 1.2 s with the message about Canada.
With the location permission given, the map is loaded and the route line and lane markers are drawn across it. The whole app peaked at **377 to 409 MB** on that trip, the 409 MB with nothing cached. Planning took 25 to 28 s from disk and 38 to 137 s with nothing cached, depending on what else the Mac was doing
(82 and 85 s for the two coast-to-coast trips in the bench).

The bench starts its trips while the app is still small (41 MB before the first one), so its table may hold less of the map than a user's session does; the 377 to 409 MB are with the map on screen.

## Time

Best readings, with little else running: New York to Los Angeles 13.9 s (decode 4.5, join 2.7, search 2.8, the rest mostly the bound), Chicago to Denver 8.4 s, cells on disk. Everything else ran while other jobs loaded the Mac, so its wall times mean little; the CSV has CPU seconds:
0.3 to 32 s, and once 62 s for Seattle to Miami (22.7 s for the same trip the other way), whose times were also taken under load.

## Time zones, and places with no road between them

- Merging and remapping the cells' zones is #312, with a test that reads one rule in New York and in Chicago time. The reference has the zones of all its cells, merged by its own code, and the 24 trips cross up to four zones. They were all taken at one departure time, and **none of the 24 routes
  carries a warning about a time-limited rule**, so the unit test is the evidence for the zones and the trips only show no regression.
- Seattle to Anchorage and Honolulu to Hilo are refused before a cell is read (#311; its tests pass here). The skeleton is only asked after that.

## What is not done

- **First guidance in under 10 s on LTE** (US-11). It needs a first route from the cells at the start while the rest loads, and the app would have to show it and swap it: `RouteModel` work beyond this story. LTE was not measured.
- **Driving a coast-to-coast route**, and the memory of a reroute that has to plan again while the app still holds the old route's roads: not checked.
- **Not run on an iPhone.** An iPhone 15 Pro was paired with the Mac; it was left alone. To measure: `-cellBench YES -cellSource net -cellLowmem YES -cellConfig auto,end4,pop30,long100 -cellTrip 5`.
- **Downloads** went down by a quarter to a third (241 to 157 MB, New York to Los Angeles), not by an order of magnitude: the local cells under the route are most of it. A coarser local level would be a new data format.
- **Assumption in the cell choice:** an unloaded cell is fetched when local roads through it at 90 km/h in a straight line could help. A faster local shortcut through a cell nothing else asked for would be missed. None was in the 172 trips.
- #339 (Anchorage to Kodiak) is as before: such a trip uses the ordinary loop. NAV-7's trips that timed out were not run again.
- If a full reroute fails with no connection, the loaded roads are gone (known from #315).

## Reproduce

```
lowbridge-cells skeleton data/ww20/cells us-highways.lbsk        # or scripts/ww/highway_skeleton.py, which also compresses
uv run python scripts/ww/whole_from_cells.py data/ww20/cells us48.graph
export MallocLargeCache=0
lowbridge-cells trips data/ww20/cells tests/nav/long-trips.json out --only seattle-miami --config auto,end4,pop30,long100 --skeleton us-highways.lbsk.xz --lowmem --trace
lowbridge-cells bound us48.graph tests/nav/long-trips.json out
lowbridge-cells trips data/ww20/cells tests/nav/long-trips.json ref --all-roads out --lowmem
python3 scripts/ww/long_trips.py ref out trips.csv
```
