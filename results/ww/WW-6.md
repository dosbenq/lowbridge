# WW-6: cell format v1 and the production cell builder

**Verdict: done, and the 45 MB target is met with a different corridor rule, not with ring 1.**

- **Same routes: 500 of 500** with the border-edge corridor (below) and with ring 1; the 500 trips of the route-quality harness, NC, the same plain
  Dijkstra on both sides as WW-5. Cells are smaller and the rule that picks them is tighter.
- **Largest trip: 43.1 MB** (border-edge corridor, p95 29.4 MB, median 11.2 MB), under the 45 MB target. **Ring 1** (the WW-5 rule, now on v1 cells)
  is 500/500 too but its largest trip is **48.2 MB** (p95 33.2, median 13.3), over the target. WW-5's numbers on its own cells were 62.7 / 42.2 / 16.8.
- **The dense Durham cell is 19% smaller** (3.27 MB to 2.64 MB) before the shape file, and the whole NC local level is 87.5 MB to 67.4 MB.
- **A bug the spike had, found and fixed here:** an OSM node id is not a unique node key (barrier nodes are split in two, 136 on NC); see "Node keys".

Contract: [docs/interfaces/graph_cells.md](../../docs/interfaces/graph_cells.md) (v1.0). Code: `scripts/ww/cells_v1.py`. Tests (CI, Durham graph at a finer cut):
`tests/test_cells_v1.py`. Per-trip rows: [WW-6-trips.csv](WW-6-trips.csv), named trips: [WW-6-named.json](WW-6-named.json).

## What v1 is (the short version; the contract has the rest)

- Version header (`LBCL`, u16 major, u16 minor): a reader rejects another major and reads any minor.
- Three levels: `local` zoom 10 (every edge), `mid` zoom 8 (secondary and up), `hw` zoom 6 (primary and up). The `mid` level is new.
- Node and shape coordinates and the CSR offsets are stored as zigzag-varint deltas (`dv`); curvature and gradient moved to an optional second file
  per cell (`.shape.xz`), bound to the main file by its hash.
- Edge key = (way, source node key, target node key, **1-byte ordinal**); restrictions name their edges by that key and say which cell each edge is in.
- `LANES`, `CONDITIONALS` and `WEEK_MASKS` are carried in every cell, renumbered like the other tables.
- The builder writes `cells.json` (key, size, sha256, raw sha256 per file), skips a file whose decoded bytes did not change since the last `cells.json`
  in its folder, and the shape file names its main file.

## Bytes per array, dense Durham cell (zoom 10 tile 282/404: 61,148 nodes, 139,942 edges)

xz of each array on its own, before = the WW-5 cell, after = v1 main file. `n/a`: not in the old cell.

| Array | Before | After | |
|---|---|---|---|
| geom (shape points) | 1,135,196 | 926,968 | delta-coded |
| n_latlon (node coordinates) | 274,280 | 249,340 | delta-coded |
| first_out (CSR) | 29,496 | 15,152 | out-degrees |
| curv | 182,040 | 0 | shape file |
| grad | 191,796 | 0 | shape file |
| e_w, e_way, e_len, e_gf, n_osm, e_tgt | 209,064 / 186,320 / 177,568 / 180,268 / 153,776 / 138,620 | same | delta coding made these *bigger* after xz (measured), so they stay raw |
| the rest (flags, labels, strings, features, attrs, ...) | 351,000 | 351,000 | unchanged |
| LANES, CONDITIONALS, WEEK_MASKS, border coordinates, restriction cells | n/a | 764 + 232 + 140 + 2,220 + 112 | new, a few KB |
| **File on disk (xz of the whole cell)** | **3,268,212** | **2,639,676** + 373,956 shape file | **-19%** main |

Raw cell: 10.2 MB to 8.2 MB. Tried and not kept: lc/lp/pb settings of xz and presets 9 and 9e (no gain: within 0.3% of preset 6, and preset 9 needs a 64 MB
decoder dictionary on the phone), byte planes instead of varints (smaller by 1%, harder to read), delta coding of way ids (bigger).

## NC totals (xz, files as the builder wrote them)

| Level | Cells | Main files | Median | p95 | Largest | Shape files | Raw main |
|---|---|---|---|---|---|---|---|
| local, zoom 10 | 176 | 67.4 MB | 0.24 MB | 1.40 MB | 2.64 MB | 12.4 MB | 194.6 MB |
| mid, zoom 8, secondary and up | 20 | 6.9 MB | 0.18 MB | 1.32 MB | 1.32 MB | 1.1 MB | 21.8 MB |
| hw, zoom 6, primary and up | 4 | 3.9 MB | 1.22 MB | 2.72 MB | 2.72 MB | 0.6 MB | 12.1 MB |

WW-5 for comparison: local 87.5 MB (largest cell 3.27 MB), hw primary 4.9 MB. The local level is 23% smaller. The whole tree is 92.4 MB with the shape files
(200 cells, a main file and a shape file each). **The middle level:** a 17 km trip no longer fetches a 4.9 MB highway tile; it fetches
the one or two `mid` tiles it overlaps, 0.2 to 1.3 MB each (cross-town trip: two `mid` tiles, 2.2 MB, against 4.9 MB at zoom 6).

## 500 trips: which cells, and how many bytes

Same Dijkstra on `weight_ms` on both sides as in WW-5 (the real cost model is WW-7). Bytes are xz bytes of the main files a cold trip fetches. "Same" = same
node sequence and time as the whole NC graph. The shape files are not fetched (routing does not read them).

| Corridor rule | Same | Median | p95 | Largest |
|---|---|---|---|---|
| ring 1 at the ends and around the route, zoom 6 highway tiles (WW-5's rule) | **500/500** | 13.3 MB | 33.2 MB | **48.2 MB** |
| the same with `mid` (zoom 8) for trips under 100 km | **500/500** | 12.3 MB | 33.2 MB | 48.2 MB |
| **border edges within 30 km of the route**, 4 km around the ends, `mid` under 100 km | **500/500** | **11.2 MB** | **29.4 MB** | **43.1 MB** |
| border edges within 15 km of the route | 499/500 | 8.1 MB | 23.1 MB | 34.2 MB |
| cells within 20 km of the route line | 499/500 | 9.4 MB | 26.9 MB | 38.8 MB |
| cells within 15 km of the route line | 499/500 | 8.5 MB | 23.1 MB | 34.1 MB |
| cells within 12 km (ends 6 km) | 499/500 | 7.6 MB | 22.7 MB | 33.2 MB |
| cells within 8 km (ends 5 km) | 496/500 | 6.6 MB | 21.0 MB | 31.4 MB |
| cells within 5 km (ends 4 km) | 489/500 | 5.9 MB | 19.8 MB | 29.2 MB |
| cells within 3 km (ends 4 km) | 478/500 | 5.5 MB | 18.1 MB | 28.2 MB |

**What the rules are.** *Ring 1*: the cells the route passes through plus every neighbour. *Cells within d km*: the cells a disk of d km around the route
line touches. *Border edges within d km*: the cells the route passes through, plus a neighbour only when a road (a border edge in the cell's border table)
leaves a loaded cell towards it from a point within d km of the route. A neighbour with no road into it is not fetched, which is where it saves bytes
against ring 1; a neighbour behind a road is fetched. The loop is the WW-5 loop: route, load what the route needs, route again until it stops asking for cells.

Per stratum (border edges within 30 km): city 112/112, median 7.8 MB, max 12.8; suburban 123/123, 9.3, 13.6; highway 133/133, 12.1, 22.0;
cross-state 132/132, 22.9, 43.1. Ring 1: city 9.7 / 15.3, suburban 10.7 / 16.4, highway 14.4 / 23.8, cross-state 25.1 / 48.2.

**A pure distance rule did not reach 500/500 here.** Cells within 12 km, 15 km and 20 km of the route all still miss one trip (c340, a cross-state trip from the coast at 34.73, -76.55 to 35.03, -78.51): the whole-graph route is
1.4 minutes quicker (158.9 against 160.3) and uses a trunk road and its connectors in two cells (zoom 10 tiles 290/404 and 291/404) that the corridor did not load. A rule that follows the
roads leaving the corridor loads them; a distance rule would need a distance of about a tile.

On the real cost model (WW-7) the 5 km rule loses ten trips, nine of them the same trips as here; the real costs do not add a kind of miss.

(An earlier version of the distance rule sampled only the four corners of its square and so under-counted tiles at 15 km and above; the rows above are from the fixed version.)

**The choice of 30 km was made on these same 500 trips** (15 km lost one), so the 500/500 here is not a held-out result. WW-7 ran both rules on **500 other trips** (generator seed 7301) with the real engine: ring 1 500/500, largest 50.0 MB (p95 34.3, median 13.3);
border edges within 30 km 500/500, largest **44.5 MB** (p95 32.0, median 11.7). So the 45 MB target holds on 1,000 trips, by 0.5 MB on the second set. Ring 1 was fixed before the first run.

## The three named trips (cold, nothing cached)

| Trip | Route | Ring 1 | Border edges 30 km | Border edges 15 km | Cells within 5 km | WW-5 (ring 1) |
|---|---|---|---|---|---|---|
| Cross-town: Duke Hospital to Southpoint | 16.6 km, 14.8 min | 13.3 MB (9 + 2 hw) | **11.6 MB** (9 + 2 mid) | 9.1 MB (6 + 2 mid) | 5.2 MB (2 + 2 mid) | 16.7 MB |
| Durham to Charlotte | 229.6 km, 131.4 min | 35.3 MB (35 + 2) | **31.6 MB** (28 + 2) | 26.5 MB (20 + 2) | 20.5 MB (14 + 2) | 44.8 MB |
| Durham to Asheville | 360.7 km, 208.4 min | 43.3 MB (48 + 2) | **37.3 MB** (41 + 2) | 28.9 MB (27 + 2) | 22.4 MB (20 + 2) | 55.9 MB |

All twelve give the same route as the whole graph. Both long trips are under 45 MB with ring 1 already (WW-5: 44.8 and 55.9).

## Node keys (a spike bug, fixed)

The `.graph` builder splits a barrier node (`NODE_FLAGS` bit 4) into two dead ends, one on each side, with the same OSM id: **136 pairs on NC**, 2 on the Durham graph.
WW-5 joined cells on the OSM id, which would merge the two sides of a barrier and let a route drive through it. v1 keys carry a repeat count in the top byte: `n_osm = osm_id | count << 56`.
A test builds Durham and checks the two keys. Edge keys that repeat (way, source, target) are 9,862 of 3,187,999 on NC (0.309%), down from 9,864 in WW-5 because two
of them were this bug. Because only cells with such nodes changed, **rebuilding NC after the fix wrote 98 of the 400 files (200 cells, main and shape file) and left 302 alone**: the incremental
builder working as meant.

## What was not done, and what is open

- **Inbound border table:** a one-way road that enters a loaded cell from an unloaded cell is not visible. It matters only at the edge of what is loaded; the border-edge corridor
  loads the neighbour behind every road that leaves near the route, so a route is not affected (WW-7 checks this with the real costs).
- **Ghost stubs at the edge of the loaded set** (`b_latlon` is in the format so a reader can draw or count them) are not used by the joiner yet.
- **Turn restrictions** whose edges lie in cells that are not loaded are counted as unknown by the reader (WW-7); the 500-trip Python check ignores restrictions, as in WW-5.
- Shape files are not fetched by anything yet (the horizon and the lane code read them; the engine's join leaves CURVATURE and GRADIENT out when they are not loaded).
- Upload and the manifest entry for `cells.json` belong to WW-1.

## Reproduce

```
uv run python scripts/ww/cells_v1.py build  --graph data/lb082/north-carolina.graph --out data/ww6
uv run python scripts/ww/cells_v1.py report --cells data/ww6
uv run python scripts/ww/cells_v1.py eval   --graph data/lb082/north-carolina.graph --cells data/ww6 --out data/ww6/eval --config hw,1,1 auto,end4,bord30
uv run python scripts/ww/cells_v1.py named  --graph data/lb082/north-carolina.graph --cells data/ww6 --out data/ww6/named --config hw,1,1 auto,end4,bord30
```

The first build of the three levels took about 75 seconds on the Mac (WW-5: about 7 minutes for four levels); one 500-trip sweep takes 3 to 10 minutes; `data/ww6` is 93 MB.
Config spelling: `<highway level>,<ends>,<route>` with `hw`, `mid` or `auto` (mid for a straight line under 100 km); `1,1` = rings; `end4` = cells within 4 km of the ends;
`buf5` = cells within 5 km of the route; `bord30` = border edges within 30 km.
