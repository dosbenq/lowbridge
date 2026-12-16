# WW-7: Swift cell store and stitcher, same routes with the real cost model (gate)

**Gate: passed on the match, timing measured on the iPhone 15 Pro.**

- **Same route and time: 500 of 500 (100%)** on the 500 route-quality trips, cells against the whole NC graph, with the engine's real costs: turn and intersection
  costs, turn restrictions, the 50 truck trips with vehicle limits, a fixed departure time. Bar: 99.5%, every difference explained. There are **no differences** with
  ring 1 (the rule fixed before the runs) and with the border-edge corridor: the same edge sequence, the same duration, and also the same distance, geometry, maneuvers (text, lanes) and warnings.
  Nothing was an equal-time tie, nothing was faster than the whole graph.
- **Bytes (cold, compressed):** ring 1 median 13.3 MB, p95 33.4, largest 48.2; border-edge corridor median 11.2 MB, p95 29.9, **largest 43.1 MB**. The 30 km of the second rule was
  chosen on these same 500 trips (15 km lost one in the Python check), and 43.1 against the 45 MB target is thin; on 500 other trips (a held-out set) it is 500/500 with a largest trip of 44.5 MB, see "Held-out trips".
- **iPhone 15 Pro (iOS 26.6.2), cold, cells read from the app's storage:** cross-town 1.8 s, Durham to Charlotte 4.2 to 5.3 s, Durham to Asheville 4.4 to 4.7 s from request to a routed answer
  (fetch is a disk read here; add the download time of the bytes). Warm (cells already decoded): 1.0, 2.8 to 3.1, 2.8 s. **Peak memory 0.7, 1.1 and 1.2 GB** (each trip in its own launch): the number to work on.
- **The two criteria that were open after the first PR** (fetching during the search, and fetching through the app's cached tile reader) are in
  "Follow-up: fetching during the search and from R2" at the end of this note. The sections before it describe the first PR.

Format: [docs/interfaces/graph_cells.md](../../docs/interfaces/graph_cells.md) (v1, WW-6). Code: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/Cells/`, harness
`Sources/lowbridge-cells`, tests `Tests/LowbridgeEngineTests/CellTests.swift`, phone harness `app/Lowbridge/Lowbridge/CellBench.swift`.
Per-trip rows: [WW-7-trips.csv](WW-7-trips.csv) and [WW-7-holdout-trips.csv](WW-7-holdout-trips.csv), phone run: [WW-7-iphone.json](WW-7-iphone.json).

## What was built

| Piece | What it does |
|---|---|
| `CellFile` | Reads a v1 cell: container, JSON header, raw and delta-varint (`dv`) arrays; rejects another major version, accepts a newer minor. |
| `CellStore`, `CellIndex` | Reads `cells.json`; fetches, decodes and caches cells; counts compressed bytes, decoded bytes and time per trip. xz goes through a decode closure: the system Compression framework by default (the codec the region downloads' `StreamDecoder` uses; the app passes `StreamDecoder` itself), anything that is not xz is read as an uncompressed cell (test fixtures, Linux). |
| `FileCellFetcher` | Reads cells from a folder (tests, Mac, the phone bench). The network fetcher is the app's `CellSource`, see the follow-up at the end. |
| `CellJoin` | Joins loaded cells into **one in-memory `.graph`** (graph.md v1.4 layout, written into a buffer and opened with `Graph`), so search, maneuvers, lanes, signs and the horizon code are unchanged. Local cells win over highway-level duplicates; shape runs are shared again across cells so `twin()` works; restrictions are rebuilt from their edge keys; a restriction with an edge in a cell that is not loaded is counted as unknown (`unknownRestrictions`). |
| `CellRouter` | The corridor loop: load the cells near the ends and the highway level for the trip, join, route with `Engine`, load what the route needs, route again until it stops asking. Rules: rings, cells within d km, or **border edges within d km of the route** (the neighbour behind every road that leaves a loaded cell near the route). |
| `Graph(base:length:release:)`, `Engine(graph:)` | Two small changes to existing types: a graph can be opened over bytes in memory, an engine over an open graph. `Graph(path:)` is now a convenience over the first. |
| `lowbridge-cells gate` | The gate: every trip on the whole graph and through the cells in one process, with edge sequence, time, distance, geometry and guidance compared, every difference classified with its cause. |
| `CellBench` + `run_cells_on_device.sh` | The phone run: installs over the existing app, copies the cells of the three named trips into Documents, runs the three trips cold and warm, writes the JSON, removes the cells. |

## The gate, 500 trips

Whole-graph answer and cell answer come from one process, same requests as `scripts/rq/compare.py` (departure Wednesday 10:00 local, base cost model, intersection costs on).
A trip is **same** when the driven edges (way, source node, target node) are equal and `duration_s` is equal to a microsecond, and distance, geometry, maneuvers and warnings are equal.

| Corridor rule | Same | Tie | Different | Bytes median / p95 / max | Cells median / max |
|---|---|---|---|---|---|
| ring 1 at the ends and around the route (WW-5's rule) | **500** | 0 | 0 | 13.3 / 33.4 / 48.2 MB | 14 / 70 |
| **border edges within 30 km of the route**, 4 km around the ends, `mid` level under 100 km | **500** | 0 | 0 | 11.2 / 29.9 / **43.1** MB | 11 / 58 |
| cells within 5 km of the route (ends 4 km) | 490 | 0 | 10 | 5.9 / 20.0 / 29.2 MB | 4 / 29 |

Per stratum, border-edge corridor: city 112/112 (median 7.8 MB, max 12.8), suburban 123/123 (9.3, 13.6), highway 133/133 (12.2, 22.0), cross-state 132/132 (22.9, 43.1). Trucks 50/50 in all
but the 5 km run (49/50). Ring 1: city 9.7 / 15.3, suburban 10.7 / 16.4, highway 14.4 / 23.8, cross-state 25.1 / 48.2.

### Held-out trips

The 30 km of the border-edge rule was picked on the 500 trips above, so it was run again on **500 other trips**: the same generator with another seed (`scripts/rq/make_trips.py --seed 7301`, same strata and the same 50 truck trips,
not used for any choice). Per-trip rows: [WW-7-holdout-trips.csv](WW-7-holdout-trips.csv).

| Corridor rule | Same | Different | Bytes median / p95 / max |
|---|---|---|---|
| ring 1 | **500** | 0 | 13.3 / 34.3 / **50.0** MB |
| **border edges within 30 km** | **500** | 0 | 11.7 / 32.0 / **44.5** MB |

Both rules hold (trucks 50/50, none unresolved). The margin under the 45 MB target is 0.5 MB, so "under 45 MB" is true on these 1,000 trips but not by much: the largest trips of the two sets are 43.1 and 44.5 MB.

**Every difference, 5 km corridor (a rule that is too tight, run to see what it loses).** Ten trips, all of them: the whole-graph route uses a road in a cell the corridor never loaded,
and the cells route is longer, never shorter, and legal (it is a route in the same graph with the same restrictions). Nine of them are also among the 11 trips the plain-Dijkstra check
of WW-6 loses at 5 km; c341 is only lost here, and c365 and c411 only there (a different cost function picks different alternatives):

| Trip | Stratum | Whole graph | Cells | Cell(s) the whole route needs (zoom 10) |
|---|---|---|---|---|
| c256 | highway | 66.6 min | 69.8 min | 290/406 |
| c340 | cross-state | 163.2 | 165.7 | 290/404, 291/404 |
| c341 | cross-state | 152.7 | 157.2 | 288/404, 291/406 |
| c344 | cross-state | 177.9 | 178.4 | 290/404, 290/405 |
| c377 | cross-state | 265.7 | 269.1 | 290/401, 291/401 |
| c418 | cross-state | 266.9 | 303.0 | 294/404 |
| c423 | cross-state | 159.2 | 162.1 | 291/406, 292/406 |
| c436 | cross-state | 130.1 | 134.8 | 289/401, 290/401, 290/402 |
| c443 | cross-state | 119.9 | 125.1 | 284/404 |
| t494 | cross-state truck | 185.2 | 185.7 | 282/404 |

Nine of ten are cross-state trips (the tenth a highway trip) and the missing cells are at columns 282 to 294 (Charlotte's longitude to the coast). In c340, which was looked at in detail, the whole-graph route leaves the
corridor for a trunk road and its connectors in two cells 20 to 30 km off the route. The 30 km border-edge rule and ring 1 load those cells and have no difference.
**Unknown turn restrictions** (an edge in a cell that is not loaded) are 1 per trip at the median and at most 8, at the edge of what is loaded; none changed a route
(the 500 are equal), and none was half found (`unresolved` is 0 in every trip).

## Time on the Mac (indicative: the Mac was busy with other runs)

Cold, per trip, from request to the answer, in one process, cells read from disk and xz-decoded (iterations: 1 or 2 for ring 1, about half each, at most 3; 3 for the border-edge rule on the median, at most 5):

| Rule | Total median / p95 / max | decode | join | route (incl. snap index and intersection model, per iteration) | graph size at most |
|---|---|---|---|---|---|
| ring 1 | 1.4 / 4.4 / 7.0 s | 0.76 / 1.9 / 2.6 s | 0.17 / 0.62 / 1.1 s | 0.48 / 1.8 / 3.5 s | 956k nodes, 2.19M edges |
| border edges 30 km | 1.7 / 5.2 / 8.4 s | 0.64 / 1.7 / 3.0 s | 0.27 / 0.86 / 1.5 s | 0.77 / 2.7 / 4.6 s | 872k nodes, 1.99M edges |

## iPhone 15 Pro (iPhone16,1, iOS 26.6.2), border-edge corridor, Release build

Cells in the app's Documents (copied by `devicectl`, removed afterwards), xz decoded by the region downloads' `StreamDecoder`. The cells were not on R2, so **the network is not in these numbers**
(the read column is a disk read, 0.01 to 0.04 s). Cold = nothing decoded; warm = the decoded cells are kept, so it is join and route only. Join and route are summed over the corridor loop's iterations
(3 for these trips). Each trip was run in **its own app launch**, so the footprint (the app's physical footprint, sampled every 20 ms) starts at 6 to 7 MB and its peak is that trip's alone.

| Trip | Cells (MB, xz) | Cold: decode | join | route | **total** | Warm total | **Peak footprint** |
|---|---|---|---|---|---|---|---|
| Cross-town, 16.6 km | 11 (11.6) | 0.64 s | 0.36 s | 0.76 s | **1.79 s** | 1.02 s | **680 MB** |
| Durham to Charlotte, 232 km | 30 (31.6) | 1.75 s | 1.19 s | 2.19 s | **5.25 s** | 3.06 s | **1,123 MB** |
| Durham to Asheville, 361 km | 43 (37.3) | 1.80 s | 0.91 s | 1.94 s | **4.72 s** | 2.76 s | **1,216 MB** |

Two other runs agree on time: three trips one after another in a single launch gave cold totals of 1.76, 4.24 and 4.37 s, the very first run 1.78, 4.28 and 4.40 s, so the spread between runs
is about 1 s on the long trips. **The first run reported a peak of 1.6 GB for Asheville; that was inflated by the test harness**, which kept the previous trip's graph and engine alive. With that fixed the same
single launch peaks at 0.67, 1.22 and 1.17 GB; the footprint at the start of the third trip was still 0.78 GB because the allocator keeps what was freed, which is why the table uses a launch per trip.

Time is in the range of the Mac gate's (median 1.7 s, p95 5.2 s). The three phone routes equal the whole graph's (duration, distance and maneuver count compared on the Mac).
**The download is not in the table:** 37 MB at 50 Mbit/s is 6 s, at 100 Mbit/s 3 s, so for the long trips the network is the largest part of a cold start, and decode (1.8 s) the next.

**Memory is the thing to work on.** 1.2 GB for a 361 km trip is a lot for an app that also draws a map, and iOS ends apps that use too much (the limit was not measured here). What was measured: 108.6 MB of decoded
cells for Asheville and a joined graph of 757k nodes and 1.69M edges. Where the rest goes was **not profiled**; the candidates are the per-cell arrays the join copies out of the decoded cells, the
engine's search state, snap index and intersection model, each built again on every iteration of the loop (the previous graph is released only when the next iteration starts).

## What was found on the way

- **Joining on OSM node ids opens barriers.** 136 pairs of dead-end nodes on NC share an OSM id; an id-only join merges them. Fixed in the v1 format with a repeat count in the node key (WW-6); the join here uses
  full keys and writes the plain OSM id to `NODE_OSM_IDS`.
- **Twins across cells:** `Graph.twin(e)` needs both directions of a road piece to share one shape run. In the cells each direction can sit in a different cell with its own copy, so the join
  de-duplicates runs by content; a test counts twins against the whole graph (equal).
- **A highway-level edge is the local cell's edge** when the source node is in a loaded local cell: dropped as a duplicate, never merged on (source, target), so parallel roads stay.
- **Restrictions** are rebuilt from edge keys and sorted by first edge. A restriction whose edges are not all in loaded cells is "unknown", counted, and not applied, so a loaded graph never invents a ban.

## What to change before building more (the verdict is go)

1. **Memory.** Drop the decoded `Data` of a cell once its arrays are copied out, join cell by cell into the output buffers instead of into per-cell `Arrays` first, and build the snap index over the corridor only.
   Target well under 1 GB for the longest trip (now 1.2 GB). Ask for the shape file only when the horizon is drawn.
2. **Fewer iterations.** The border-edge rule needs 3 on the median (ring 1: 2); each iteration joins and routes again. Joining only the new cells into the previous graph, and seeding the first
   load with the straight-line corridor, would take it to 1 or 2.
3. **Download.** Fetch the cells of one iteration in parallel (they are independent files), start with the highway and end cells while the first answer is computed, and keep the decoded cells of the last trip for the reroute.
4. **Fetch inside the search** (the acceptance criterion's literal form, not done): the border-edge rule after each answer already gives 43.1 MB against 48.2 for ring 1 with the same routes; a hook in
   the search would fetch only the border edges it actually pops; whether that saves more than the 15 km rule (34.2 MB, one miss in the Python check) does is not measured.
5. **A larger corridor test:** the 500 trips are all NC. A region with sparse roads (fewer border edges) or a dense one (more, 5 to 10 MB cells) changes the byte numbers, not the loop.

## Reproduce

```
# cells: scripts/ww/cells_v1.py build (WW-6); then
cd engine/swift/LowbridgeEngine && swift build -c release
.build/release/lowbridge-cells gate data/lb082/north-carolina.graph data/ww6 tests/rq/trips500.json data/ww7/gate --config auto,end4,bord30
.build/release/lowbridge-cells gate ... --config hw,1,1                       # ring 1
.build/release/lowbridge-cells route data/ww6 request.json --config auto,end4,bord30 --list-cells cells.txt
DEVELOPMENT_TEAM=<team> app/Lowbridge/run_cells_on_device.sh data/ww6 cells.txt auto,end4,bord30      # the phone run
swift test --filter CellTests                                                                          # 11 tests, Linux too
```

The gate takes 20 to 40 minutes per 500 trips on a busy Mac (`nice` it). Config spelling is the same as `scripts/ww/cells_v1.py`: `<hw|mid|auto>,<end>,<route>`; `1,1` = rings, `end4` = cells within 4 km of the ends,
`buf5` = cells within 5 km of the route, `bord30` = border edges within 30 km of the route.

## Follow-up: fetching during the search and from R2

### Fetch a neighbour when the search pops a border edge

The engine's search can now report which nodes it pops, from either end (`Router.popped`, off unless a caller asks). The join reports which border
edges of the loaded local cells lead to a cell that is not loaded. The corridor rule `pop30` puts the two together: after a round's search, a
neighbouring cell is fetched if **the search popped a node with a border edge into it, and that node is within 30 km of the route found**. The cells the
route itself crosses are always fetched. Then join and search again, until nothing new is asked for. A graph is immutable, so "fetch when popped" is per round:
every cell popped in a round is fetched together, which is also what a network wants.

Same gate as above: real costs, 50 truck trips per set, edges, time, distance, geometry, maneuvers and warnings compared with the whole NC graph.
The second set (seed 7301) played no part in choosing the rule. Per-trip rows: [WW-7-search-fetch-trips.csv](WW-7-search-fetch-trips.csv).

| Rule | Same, 500 trips | Same, 500 other trips | Median | p95 | Largest |
|---|---|---|---|---|---|
| ring 1 | 500 | 500 | 13.3 / 13.3 MB | 33.4 / 34.3 MB | 48.2 / 50.0 MB |
| border edges within 30 km (no search) | 500 | 500 | 11.2 / 11.7 MB | 29.9 / 32.0 MB | 43.1 / 44.5 MB |
| **border edges the search pops, within 30 km** | **500** | **499** | **6.2 / 6.2 MB** | **27.5 / 28.4 MB** | **40.0 / 39.9 MB** |

(Two numbers in a cell: the first set / the second set. Bytes are compressed cells, cold.)

- **999 of 1,000 (99.9%) against a bar of 99.5%**, at about half the median download of ring 1.
- **The one difference** is c418 of the second set (cross-state): the whole-graph route takes 172.5 min and uses a road in cell 286/406, which no round asked for;
  the cells route takes 173.2 min, 41 s (0.4%) longer. It is a legal route in the same graph. Ring 1 and the 30 km rule without the search do not lose it, so there is a
  real trade: one slightly longer route in a thousand for 45% less data on the median trip.
- **Rounds:** median 2, p95 4, at most 5. On the Mac (heavily loaded by other work, so only indicative) a cold trip took 1.9 s on the median and 10.5 s at p95 from local files.
- **Without the 30 km limit** the search asks for much more on long trips: on every fifth trip of the first set (100 trips, all the same route) p95 was 37.3 MB and the largest 50.9 MB,
  against 25.6 and 40.0 with the limit.
- **What it does not see:** a one-way road that enters a loaded cell from a cell that is not loaded is invisible to the backward search (the border table lists outgoing edges only).

### Fetching through the app's cached tile reader

- `scripts/ww/pack_cells.py` packs a cell tree into one PMTiles file per level (a tile = that cell's `.cell.xz`), next to `cells.json`.
  `scripts/ww/publish_cells.sh` uploads a set under `cells/<version>/` in the basemap's bucket and verifies it through the public address. It only adds files and does not touch `world.json`.
- `CellArchive` (app/Regions) reads a cell with the basemap's own pieces: `PMTilesReader` for range requests, `TileDiskCache` for what stays on the phone, and checks each cell
  against the sha256 in `cells.json` before caching it. It has its own cache folder (300 MB), because the basemap's cache drops other versions when the basemap changes.
- `CellSource` (app) gives that to the engine's `CellStore` over `HTTPByteSource`, on the same metered session as map tiles. A round's cells are fetched six at a time; a cancelled
  route cancels the requests, and no connection ends in an error after the timeout.
- **Tested:** six unit tests on a packed fixture (read per level, cache and relaunch without network, offline, wrong bytes refused), and end to end in the iOS simulator against a local
  HTTP copy of the bucket: cold (all files over HTTP), then from the disk cache with no requests for cells, then warm, same route.
- **Published:** the NC set is in the bucket as `cells/nc-20261215-v1/` (78.4 MB, four files), each verified by sha256 through the public address. Deleting that folder undoes it.

### iPhone 15 Pro, from the real bucket

Release build, rule `pop30`, one run of each trip on 2026-12-16 over the public r2.dev address (connection type not recorded). **Cold** = cell cache emptied, so every cell comes over the network;
**disk** = cells in the on-phone cache, nothing decoded; **warm** = cells decoded. All nine answers have the whole graph's duration to the millisecond. Raw numbers: [WW-7-iphone-r2.json](WW-7-iphone-r2.json).

| Trip | Cells | Downloaded | Cold: index + fetch | decode | join + route | **Cold total** | From disk | Warm |
|---|---|---|---|---|---|---|---|---|
| Cross-town, 16.6 km | 4 | 5.2 MB | 0.57 + 0.48 s | 0.24 s | 0.22 s | **1.5 s** | 0.45 s | 0.20 s |
| Durham to Charlotte, 232 km | 23 | 27.8 MB | 0.18 + 1.56 s | 1.26 s | 2.68 s | **5.7 s** | 3.9 s | 2.8 s |
| Durham to Asheville, 361 km | 31 | 29.8 MB | 0.21 + 2.71 s | 1.34 s | 2.47 s | **6.8 s** | 3.8 s | 2.5 s |

"Index" is reading `cells.json` (the first trip's includes opening the connection). The three trips ran in one launch, so peak memory here (0.5 to 1.1 GB) is not per trip. This is one run per trip on one connection;
cellular was not measured.

- **Scope:** this is the fetch path, reachable from the measuring mode. The app's Directions still route on the installed region; switching them to cells, with prefetch and reroutes, is #294 and #299.
