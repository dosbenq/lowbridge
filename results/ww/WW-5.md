# WW-5: cut the NC graph into cells, stitch on demand, same routes? (routing gate)

**Verdict: go**, with one setting that matters and one limit on what was tested.

- **Same routes: 500 of 500 (100%)** with a ring of 1 local cell around the start, the end and every cell the route passes through.
  Same node sequence and the same travel time as the whole-NC graph on every trip. The bar was 99%.
- **Long trips fetch under 60 MB (compressed):** Durham to Charlotte 44.8 MB, Durham to Asheville 55.9 MB. The bar was under 60 MB.
- **It is close on size.** The largest of the 500 trips (a cross-state one) fetches **62.7 MB**, and the p95 is 42.2 MB.
  With a ring of 0 around the route the sizes fall (max 38.8 MB) but only **491 of 500 (98.2%)** trips match, which is below the
  bar. So the pass depends on the ring of 1, and the cell size is what to work on (see "What has to change").
- **Limit of the test.** Both sides route with the same plain Dijkstra on `weight_ms`, in Python. That proves the cut and the join
  change nothing. It does not prove it for the engine's own cost model (turn and intersection costs, turn restrictions, vehicle
  limits); see "What was and was not tested".

Design note: [docs/interfaces/graph_cells.md](../../docs/interfaces/graph_cells.md). Code: `scripts/ww/graph_cells.py`. CI test on the
Durham graph at a finer cut: `tests/test_graph_cells.py`. Per-trip rows: [WW-5-trips.csv](WW-5-trips.csv).

## Setup

- **Graph:** the NC `.graph` version 1.4 (`data/lb082/north-carolina.graph`, 1,377,462 nodes and 3,187,999 directed edges, built
  2026-12-15T21:26:45Z from the Geofabrik extract of 2026-12-13). Not committed (git-ignored, 282 MB).
- **Cut:** local level at zoom 10 (all edges), highway level at zoom 6 (edges up to a cutoff of primary, secondary or tertiary; the
  cells for all three were built). Cells contain everything a route and a drive need: nodes, edges, geometry, curvature, gradient, labels,
  signs, strings, attributes, features, turn restrictions by edge key, and the border table. Real `xz` (preset 6) on real files.
- **Trips:** the 500 trips of the route-quality harness, `tests/rq/trips500.json` (seed 192: 112 city, 123 suburban, 133 highway,
  132 cross-state; 50 of them trucks).
- **Baseline:** Dijkstra on the whole graph, snapped to the nearest graph node, one cheapest edge per node pair.
- **Stitcher:** reads the cell files, joins them on OSM node id, runs the same Dijkstra. Loads the ring of cells around the start and
  the end plus every highway tile overlapping the box around both points (0.25 degrees margin). Then it loads the cells the route passes
  through (plus the ring), routes again, and repeats until the route stays inside loaded cells. Nothing is cached between trips for the
  MB figures: a trip is charged for the compressed bytes of every cell it loaded.

## Cell counts and sizes (real files)

| Level | Cells | Raw total | xz total | xz median | xz p95 | xz largest | Raw median | Raw p95 | Raw largest |
|---|---|---|---|---|---|---|---|---|---|
| local, zoom 10 | 176 | 254.4 MB | 87.5 MB | **0.30 MB** | 1.74 MB | 3.27 MB | 0.91 MB | 5.20 MB | 10.18 MB |
| highway, primary and up, zoom 6 | 4 | 15.6 MB | 4.9 MB | 0.74 MB | 3.15 MB | 3.45 MB | 2.43 MB | 9.83 MB | 10.71 MB |
| highway, secondary and up | 4 | 27.7 MB | 8.6 MB | 1.24 MB | 5.58 MB | 6.13 MB | 4.15 MB | 17.74 MB | 19.42 MB |
| highway, tertiary and up | 4 | 50.7 MB | 16.2 MB | | | 11.87 MB | | | |

- **Against the estimate of 0.4 to 1 MB compressed for a typical local cell:** the median is 0.30 MB, below the range, because most
  of NC is rural. The mean is 0.50 MB (87.5 MB over 176 cells), inside it. The cells that matter for trips are the dense ones around
  Charlotte, Raleigh, Durham and Greensboro, 1.7 to 3.3 MB each.
- 4 NC primary-and-up tiles hold all of NC's primary roads in 4.9 MB. Two of those are corner touches of 2 nodes (4 KB each), harmless.
- The whole `.graph` is 282 MB raw, so the 176 cells together (254 MB raw, 87.5 MB xz) are no larger than the file they come from.
- **Where the bytes go** (xz of each array, a dense cell with 61k nodes and 140k edges): shape points 35%, node coordinates 8%,
  `weight_ms` 6%, gradient 6%, way ids 6%, curvature 6%, the rest under 6% each. A median cell is the same story (shape points 41%).

## Same route as the whole graph (500 trips)

| Setting | Same route and time | Differ | Median fetched | p95 | Largest |
|---|---|---|---|---|---|
| primary and up, ring 1 at the ends, **ring 0** around the route | 491 / 500 (98.2%) | 9, all long | 16.2 MB | 28.2 MB | 38.8 MB |
| primary and up, ring 1 at the ends, **ring 1** around the route | **500 / 500 (100%)** | 0 | 16.8 MB | 42.2 MB | **62.7 MB** |

Per stratum (ring 1): city 112/112, suburban 123/123, highway 133/133, cross-state 132/132. Fetched MB per stratum, median and p95:
city 12.3 and 16.9, suburban 13.6 and 19.4, highway 18.4 and 26.5, cross-state 31.8 and 52.1. One trip exceeds 60 MB.

**Why the 9 differ at ring 0** (all long: 1 highway, 8 cross-state): the whole-graph route uses a local road in a cell that the
stitched corridor had not loaded, typically a parallel road next to the highway that is 0.2% to 3.8% quicker than staying on it
(for example 103.2 min against 107.1 min). The stitcher's answer is never quicker than the whole graph's (no case of that, which would
mean a bad join) and never an equal-time tie. Loading one more ring of cells around the route removes all nine.

**Highway cutoff.** The match sweep ran only for primary and up. Secondary and tertiary were not swept (the run was stopped to spare the
Mac, which was at a load average above 500 overnight), because a ring of 1 already reaches 100% and a wider highway level only adds bytes:
for the three named trips below, the secondary level costs 3.7 to 3.8 MB more and gives the same routes.

## The three named trips (cold fetch, nothing cached)

| Trip | Route | Local cells | Highway tiles | Fetched, xz | Fetched, raw | Same route as whole graph |
|---|---|---|---|---|---|---|
| Cross-town: Duke Hospital to Southpoint | 16.6 km, 14.8 min | 9 | 2 | 16.7 MB | 50.8 MB | yes |
| Durham to Charlotte | 229.6 km, 131.4 min | 35 | 2 | **44.8 MB** | 134.8 MB | yes |
| Durham to Asheville | 360.7 km, 208.4 min | 48 | 2 | **55.9 MB** | 163.4 MB | yes |

At ring 0 around the route: Charlotte 22 cells, 35.4 MB; Asheville 27 cells, 35.8 MB; both also the same route. With the secondary
highway level: cross-town 20.4 MB, Charlotte 48.5 MB, Asheville 59.6 MB.

Even the cross-town trip fetches 16.7 MB: 11.8 MB is the 9 local cells (the ring around Durham's dense cells) and 4.9 MB is the two
highway tiles it overlaps. The first is the ring at the ends; the second is a whole-tile fetch for a 17 km trip. Both are fixable
(below), but this is what the prototype pays.

## What was and was not tested

- **Same router on both sides, on purpose.** Plain Dijkstra on `weight_ms`. No turn costs, no intersection costs, no turn
  restrictions, no vehicle limits, no destination-only rules, no conditional rules. The 50 truck trips are routed as cars on both sides.
  This tests whether cutting and joining changes the answer, with nothing else different. The engine's routes (Swift, with turn and
  intersection costs) were not run on cells. Turn costs and restrictions look at one or two edges around a node, which a cell join
  keeps (restrictions are stored by edge key), but a corridor chosen with those costs could differ from the one chosen here. **That is
  the next thing to prove, in the engine, not in Python.**
- **Snapping:** both sides snap to the nearest node of what they have; the trip endpoints are node coordinates, so they agree.
- **Not measured:** load and join time on a phone, memory of the join, the speed of the Swift stitcher, the network (this counts compressed bytes, not
  round trips), live traffic and speed-factor lookup by edge key.
- **Edge keys:** `(way, source node, target node)` is **not** unique on NC: 9,864 of 3,187,999 directed edges (0.31%) repeat a key. A
  one-byte ordinal fixes it, but the ordinal is only as stable as the way's split in OSM (design note, "Stable keys").

## What has to change (it passes, but not with room)

1. **Shrink the cell.** Shape points are 35 to 41% of a cell and are stored as absolute `i32` pairs: delta-encoding them and the node
   coordinates would plausibly save a quarter of the bytes. Gradient and curvature (12%) could be fetched on demand, since routing does
   not read them. Either gives room under 60 MB for the longest trips. (Not measured here; these are estimates from the table above.)
2. **Stop fetching a ring where it is not needed.** Ring 1 around the whole route is why the largest trips pass 60 MB; ring 0 failed on 9
   trips only because the corridor lacked parallel local roads next to a highway. A ring of 1 only where the route leaves a highway
   tile, or a stitched search that fetches a border neighbour when it pops a border edge (the border table already names it), would
   find those roads without a full ring.
3. **A smaller highway fetch for short trips.** A z6 tile is a 4.9 MB (primary) to 8.6 MB (secondary) fetch for a 17 km trip that never
   needs it. A trip whose route fits inside its local cells should skip the highway level; a middle level (zoom 8) would split it.
4. **Redo the check in the engine** (Swift, real cost model), on the 500 trips, before the full cell system is built.
5. Turn restrictions that span cells and the LANES, CONDITIONALS and WEEK_MASKS tables still have to be put into the cell format
   (14.5 KB for all of NC, so no size impact).

## Reproduce

```
uv run python scripts/ww/graph_cells.py build --graph data/lb082/north-carolina.graph --out data/ww5
uv run python scripts/ww/graph_cells.py eval  --graph data/lb082/north-carolina.graph --cells data/ww5 --out data/ww5/eval --config primary,1,0 primary,1,1
uv run python scripts/ww/graph_cells.py named --graph data/lb082/north-carolina.graph --cells data/ww5 --out data/ww5/named --config primary,1,0 primary,1,1 secondary,1,1
```

The build took about 7 minutes and `data/ww5` is 120 MB; the whole-graph reference for 500 trips took about 15 minutes and each
stitched sweep 24 to 32 minutes (single process, `nice`d; the Mac was heavily loaded).
