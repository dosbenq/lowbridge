# Graph cells (`.cell`): routing from fetched pieces of the road graph

**Status: v1.0** (WW-6; the WW-5 spike was the prototype, `results/ww/WW-5.md`). Contract between the cell builder
(`scripts/ww/cells_v1.py`, Python) and the cell readers (the Swift `CellStore`, WW-7, and the Python stitcher). A reader rejects a
different **major** version and reads any **minor** it knows or newer (unknown arrays are ignored). Anything marked **open** is a decision
the later stories still have to take.

## Why

A whole-region `.graph` is 280 MB for North Carolina. For worldwide maps on demand the phone should fetch only the road data a trip
touches, the way it fetches map tiles. A cell is that unit. It carries what the engine needs to route, to explain the route (names,
lanes, signs, features) and to apply vehicle rules (limits, conditional access, turn restrictions), cut from a `.graph`
(docs/interfaces/graph.md) and joined back on stable keys.

## Levels

| Level | Tile zoom | Edges inside | Size of a tile at NC's latitude | Used for |
|---|---|---|---|---|
| `local` | 10 | every edge of the `.graph` | about 31 km by 25 km | the ends of a trip, and the cells near the route |
| `mid` | 8 | `road_class` up to secondary (0 to 3) | about 125 km by 100 km | the long middle of a trip under about 100 km |
| `hw` | 6 | `road_class` up to primary (0 to 2) | about 560 km by 460 km | the long middle of a longer trip |

(The class cutoffs and zooms are in `cells.json` under `levels`, so a reader never hard-codes them.) A tile is the Web Mercator
(slippy map) tile `z/x/y`, so a client computes the cells that cover a point without a lookup table. The levels are independent sets of
files: a `local` cell never refers to a `mid` or `hw` cell. They meet only through shared nodes.

Only edges of one level are in that level's cells. A primary road is therefore in a `local` cell, a `mid` cell and an `hw` cell; the
duplication is the price of fetching the highway levels on their own.

## Files and the cell index

```
<level>/<zoom>/<x>/<y>.cell.xz      main file: everything routing and guidance need
<level>/<zoom>/<x>/<y>.shape.xz     optional shape file: curvature and gradient (fetched on demand; absent when the graph has none)
cells.json                          the index (below)
```

xz is LZMA2 in an `.xz` container (preset 6, 8 MB dictionary), decoded by the same streaming decoder as region files (#183). A cell is
a few MB at most, so a reader may decode it into memory.

`cells.json`:

```json
{"format": "lowbridge-cells", "format_major": 1, "format_minor": 0,
 "graph": {"built_at": "...", "version": "1.4", "country": "US", "nodes": 1377462, "edges": 3187999, "edge_key_duplicates": 9862},
 "levels": {"local": {"zoom": 10, "max_road_class": null}, "mid": {"zoom": 8, "max_road_class": 3}, "hw": {"zoom": 6, "max_road_class": 2}},
 "cells": [{"key": "local/10/282/404", "level": "local", "zoom": 10, "x": 282, "y": 404, "nodes": 61148, "edges": 139942, "border": 475,
            "raw": 0, "raw_sha256": "...", "size": 0, "sha256": "...", "shape_raw": 0, "shape_raw_sha256": "...", "shape_size": 0, "shape_sha256": "..."}]}
```

`size` and `sha256` are of the file as stored (the `.xz`), for the manifest and for upload; `raw_sha256` is of the decoded cell. A cell
that does not exist (open sea, no roads of that level) has no row. The manifest (WW-1) lists `cells.json` and the client reads it first.

**Incremental builds.** The builder compares the new decoded bytes of every file with `raw_sha256` of the previous `cells.json` in its output
folder and writes only the ones that changed (the rest are left as they are and keep their row). An upload step compares `sha256`.
A shape file names its main file by `cell_raw_sha256` in its header; a reader that fetched a shape file for a different main file
refuses it.

## Which cell owns what

- A node belongs to the cell whose tile contains its coordinates. A cell holds the nodes inside its tile that at least one of the level's
  edges touches.
- An edge belongs to the cell of its **source** node. Its geometry may leave the tile; it is stored in full with the edge.
- An edge whose target is in another cell is a **border edge**: it carries no local target index (`e_tgt` = `NONE`); the **border table**
  names the target.

## Stable keys

Node ids in the `.graph` (`0..n-1`) change with every build. Cells therefore use OSM ids:

- **Node key:** `n_osm`, a `u64`: the OSM node id in bits 0 to 55 and, in bits 56 to 63, a repeat count. The `.graph` builder splits a
  barrier node (`NODE_FLAGS` bit 4) into two dead-end nodes, one on each side, both with the same OSM id (136 pairs on NC). Joined on the id
  alone they would become one node and open the barrier, so the second node with an id gets count 1, a third 2, in node order. Any other node
  has count 0, so its key is its OSM id. The same node has the same key in every cell, which is what makes stitching a join on one column.
  A reader that wants the OSM id masks the key with `(1 << 56) - 1` (the joined `.graph`'s `NODE_OSM_IDS` holds the id).
- **Edge key:** `(way id, source node key, target node key, ordinal)`: `e_way`, the two end nodes, and `e_kord`, one byte. The first three
  are not unique on North Carolina (9,862 of 3,187,999 directed edges, 0.31%, repeat an earlier key: the same way visits the same two
  nodes twice, for example a loop road closing on itself). `ordinal` is 0 for the first edge of a key and counts up in graph order, so the
  full key is unique, and identical for the same edge in a `local`, a `mid` and an `hw` cell.
- **Stability limit.** The three first fields are stable while OSM keeps the way and its nodes. The ordinal is only as stable as the order
  of the repeats: a rebuild that splits a looped way differently, or that adds one more edge with the same three values, renumbers it.
  Anything keyed by edge key (speed factors, live traffic, turn restrictions) must tolerate a miss, and a miss on an ordinal above 0 is
  expected after a data update. Ordinal 0 (99.69% of edges) is stable. The ordinal saturates at 255.
- Speed factors and traffic: a client looks them up by edge key. A key never mentions a cell, so the same factor applies whichever level
  the edge was read from.

## Container

```
"LBCL" | u16 major (1) | u16 minor (0) | u32 header_length | JSON header | arrays, each starting at a multiple of 16
```

The JSON header (UTF-8, padded with spaces so the arrays start 16-aligned) is `{"meta": {...}, "arrays": [[name, dtype, shape, offset, encoding, stored_bytes], ...]}`.
`offset` is from the end of the header. `dtype` is a numpy string (`<u4`, `<i4`, `<u8`, `u1`, `i1`, `|V12`); all integers are little-endian.
`encoding` is:

- `raw`: the array's bytes as they are (`stored_bytes` = count x item size).
- `dv`: delta, then zigzag varint (below). Used for `n_latlon`, `b_latlon`, `geom` and `first_out`.

**`dv`.** Take the array in C order. Along axis 0 replace each row by its difference from the row before it (the first row from zero), per
column. Write every resulting integer, in C order, as a zigzag LEB128 varint: `z = (v << 1) ^ (v >> 63)`, then 7 bits at a time, low
bits first, bit 7 set on every byte but the last. A reader decodes `count` varints (count = product of `shape`), reshapes, and
takes the running sum along axis 0 (in 64-bit, then converts to `dtype`). `first_out` is thus stored as the out-degree of each node.

`meta` (cell file): `format`, `level`, `zoom`, `x`, `y`, `nodes`, `edges`, `border_edges`, `shape_points`, `graph_built_at`,
`graph_version`, `country` (METADATA.country, the engine reads the driving side from it), `timezones` (METADATA.timezones, indexed by
`conds.tz`). The shape file's meta has `cell_raw_sha256`, `edges` and `shape_points` instead, and the arrays `curv` and `grad`.

## Arrays of a main file

Cell-local indices throughout: node `i` is row `i` of the node arrays, edge `j` row `j` of the edge arrays; tables are renumbered so a
cell reads alone. `nn` nodes, `ne` edges, `nb` border edges.

| Group | Array | Type | Meaning |
|---|---|---|---|
| nodes | `n_osm` | `u64` [nn] | node key |
| | `n_latlon` | `i32` [nn,2] `dv` | lat_e7, lon_e7 |
| | `n_flags` | `u16` [nn] | NODE_FLAGS (graph.md) |
| edges (CSR by source node) | `first_out` | `u32` [nn+1] `dv` | out-edges of node `i` are `first_out[i] ..< first_out[i+1]` |
| | `e_tgt` | `u32` [ne] | target node (cell-local), or `NONE` for a border edge |
| | `e_w`, `e_len` | `u32` [ne] | `weight_ms`, `length_dm` as in the `.graph` |
| | `e_flags` | `u16` [ne] | edge flags (graph.md) |
| | `e_rc`, `e_sp` | `u8` [ne] | `road_class`, `speed_kmh` |
| | `e_way` | `u64` [ne] | way id |
| | `e_kord` | `u8` [ne] | key ordinal |
| | `e_gf`, `e_gc` | `u32`, `u16` [ne] | first shape point in `geom` (or `NONE`) and count; the two directions of a road piece share one run, as in `.graph` (reversed shape = flag bit 0) |
| | `e_attr`, `e_label` | `u32` [ne] | row of `attrs`, of `labels` |
| border table | `b_edge` | `u32` [nb] | index of the border edge in the cell |
| | `b_osm` | `u64` [nb] | target node key |
| | `b_cell` | `u32` [nb] | the target's tile at this level, `x << 16 \| y` |
| | `b_latlon` | `i32` [nb,2] `dv` | the target's coordinates (lets a reader draw or count a stub without its cell) |
| shape | `geom` | `i32` [sp,2] `dv` | shape points of the cell's edges |
| tables | `attrs` | `u32` [k,8] | `EDGE_ATTRS` rows used here (graph.md); `turn_lane_first` and `cond_first` are renumbered into the tables below |
| | `lanes` | `u16` [] | `LANES` (turn-lane masks) of those rows |
| | `conds` | `u8` [c,24] | `CONDITIONALS` rows (graph.md) used by those rows or by restrictions here; `week_mask` indexes `weeks`, `raw` is an offset into `strings`, `timezone` indexes `meta.timezones` |
| | `weeks` | `u8` [w,84] | `WEEK_MASKS` rows used by `conds` |
| | `labels`, `signs` | `u32` [l,4], [l,2] | `LABELS` and `LABEL_SIGNS` rows used here (string offsets into `strings`) |
| | `strings` | `u8` [] | a new string pool (`u16` length + bytes, offset 0 = empty string) |
| rules | `feat` | 12 bytes x f | `FEATURES` of the cell's edges (graph.md), `edge` = cell-local index, sorted by edge then `frac` |
| | `tr_meta` | `u32` [r,4] | per turn restriction starting in this cell: count of edges, `applies_to`, `except`, row of `conds` or `NONE` |
| | `tr_keys` | `u64` [E,4] | the edges of each restriction, in order (E = sum of counts), each as an edge key (way, source, target, ordinal) |
| | `tr_cell` | `u32` [E] | the tile (`x << 16 \| y`, at this level's zoom) of each of those edges |

Shape file: `curv` (`i8` [sp], CURVATURE of each shape point, same order as `geom`) and `grad` (`i8`, GRADIENT steps of the cell's edges in edge
order, `max(1, ceil(length_dm / 500))` per edge, -128 unknown). Both are in `.graph` units, so the horizon code reads them unchanged.

## Turn restrictions that cross cells

A restriction is stored in the cell of its **first** edge, and only at a level whose edges include every edge of it (a restriction that
touches a minor road is in `local` cells only). Each edge is named by edge key, and `tr_cell` says which cell it lives in. A reader
resolves a restriction when every cell in its `tr_cell` is loaded. If one is **not** loaded, the restriction is **unknown**, not absent:
the reader counts it (`unknownRestrictions`) and a router must not treat the turn as free to take without saying so (WW-7 reports the
count). The corridor loop only stops once every cell the route crosses is loaded, so a restriction on the route is resolved; the unknown ones sit at the
edge of what is loaded (WW-7: a median of 1 per 500-trip route, at most 8, and no route changed).

## Joining cells (the rules a reader follows)

1. Read each loaded cell. Nodes are matched across cells by `n_osm`; edges by edge key.
2. A border edge whose target key is among the loaded nodes continues there. If it is not, the reader drops the edge (a stub to a ghost
   node is possible with `b_latlon` and is **open**: it keeps junction leg counts right at the edge of what is loaded, and is only worth it
   if a route can end near that edge).
3. **Duplicates:** an edge that arrives from two levels has one key. A reader keeps the edge of the `local` cell where one is loaded and
   skips the `mid` or `hw` edges whose source node lies in a loaded `local` cell. Edges are never merged on (source, target) alone:
   parallel roads between the same two nodes are real and stay.
4. Highway-level nodes with no `local` cell loaded have only the edges of that level, so junction costs there are a lower bound
   (fewer legs); the corridor loop loads the `local` cell as soon as a route enters such a node (below).

## Stitching (corridor loop)

1. Load the `local` cells within the **end radius** of the start and the end (ring 1 of tiles, or a distance in km), and the highway level's
   tiles overlapping the box around both points (margin 0.25 degrees): `mid` for a straight line under about 100 km, `hw` above.
2. Join, route.
3. Load the `local` cells within the **route radius** of the route (the cells it passes through plus a ring, or the cells within a distance of
   the route line) and every cell holding a node of the route. Join again and route again, until the route stays inside cells that are loaded.

In place of a route radius, a reader may fetch **what the search asks for**: the cells behind the border edges whose source node the route search popped, limited to
edges within a distance of the route found (`pop30` in the Swift router; `results/ww/WW-7.md` has the measurements).

**Hosted form.** For range requests a cell tree is packed as one PMTiles file per level, `cells/<version>/<level>.pmtiles`, with `cells/<version>/cells.json` next to them; a tile's
bytes are the stored `.cell.xz` of the same z/x/y (`scripts/ww/pack_cells.py`). A version's files never change.

**Large sets.** The United States set is built one zoom-6 tile at a time (`scripts/ww/us_cells.py`, `results/ww/WW-20.md`); the files are the same format. Its `cells.json`
carries only the fields readers use (no shape fields, since no shape files are built), and each cell's `meta.timezones` is the zone of that cell's roads, so cells of one set can differ in it.

The result is exact within what is loaded. It differs from the whole-graph route only when that route needs a road that was not loaded
(`results/ww/WW-6.md` counts each reason).

## Long trips

The loop above holds every road of every cell it loads, which is gigabytes for a trip across the country (`results/nav/NAV-1.md`). From 100 km the Swift router
(`CellLongTrip.swift`, `long100` in the corridor config) joins a **thinned** graph from the same cells:

1. **First route.** The highway skeleton (below) gives the least highway time from the start and to the end at every junction, so the highway tiles a good route can use are known before
   anything is fetched. Those `hw` cells, the local cells at the stops and the local cells under the skeleton's best way are read. Away from the stops only roads up to `road_class` 3 (secondary) are joined.
2. **Bound.** The search never charges a road less than its floor (`SearchFloor.swift`): `weight_ms` times the factor of its class and place at the trip's time of day (below 1 for highways outside towns; 1 for heavy trucks, which choose by other times), plus the signals, signed stops
   and minor-road preference that are sure to count. Town or country is told from the junctions of the loaded cells and from the town squares of the skeleton file (below), which know the towns on highways whose side streets are not loaded; a town that neither knows can only make a road cheaper. Two plain Dijkstra searches over every road of the loaded cells (times only, about
   16 bytes a road, `CellBound.swift`) give `from` and `to`. A road with `from + floor + to` above what the search paid for the route found is on no better route, whatever its class, and is left out; all others are joined.
   Avoided roads count at the search's price.
   **Road budget:** when more than 3.5 million roads are possible (fewer where the phone has less memory to give: 150 bytes a road, 150 MB kept for the rest of the app), a bound that is a little over is tried once
   with a lower limit; the route is still proven when it comes in under it. Else the smallest road classes are left out in the middle and the route carries the warning `roads_left_out`. Over 4.5 million with only primary roads and up, or over what fits in memory, the
   trip is refused (`too_many_roads`). When over twice the budget is possible, no more cells are read to complete the bound.
3. **More cells.** A local cell that is not loaded is fetched when a route that fast could pass through it: leave the known roads at one node and come back at another in the same cell, at 90 km/h in a straight line,
   no more than 10 s later than the known roads get there. Then step 2 again.
4. **Exact costs.** Every road is kept within 10 km of a stop, in the zoom-15 tiles under the route and next to them (two tiles to each side: a road's cost depends on the junction density around it), and the cells that ground or a side road of the route's junctions lies in are loaded. Roads left out elsewhere can only make the rest look cheaper, so the loop is: route, take in full what the route touches,
   route again, until the route lies wholly on ground read in full and its time is within the bound.

**What it does not promise:** a way through local roads only that crosses more than one unloaded cell without meeting a known road, or that is faster than 90 km/h in a straight line; and a ferry in a cell nothing else asked for (ferries are not in the `hw` level).
A trip with no highway between its stops uses the ordinary loop. A restriction that names a road left out counts as unknown, like one whose cell is not loaded.

**Highway skeleton (`.lbsk`).** The `hw` level of one set as a plain graph: dead ends removed, each chain of road pieces between two junctions one edge, a node at least every
5 km. `"LBSK"`, then unsigned LEB128 varints (zigzag where signed): version (2; 1 ends after the bits), nodes and edges of the graph the set was cut from (a reader allows more time when the skeleton is another set's), `n`, `m`; per node
latitude and longitude in 1e-4 degrees as signed differences from the node before, and its out-degree; per edge the target minus the source (signed); per edge the time in 0.1 s; per edge one byte of bits (1 toll, 2 ferry, 4 motorway); per edge one byte, the share of its time that is in towns, in 255ths, rounded down; then the town squares.
**Town squares:** every 0.01 degree square with at least 15 junctions per km2 (`urban_junctions_per_km2`), by the engine's own rule on every road of the set: the limit times 10; the number of rows; per row the latitude
index minus that of the row before, the number of runs, and per run the squares skipped since the last run (from -180 degrees) and its length. The area of a square is taken as large as it is anywhere in it, so a square is never listed that the engine takes for country.
They are computed from the cells alone, so they are OpenStreetMap data of the same date and under the same licence (ODbL). `lowbridge-cells towns <skeleton> <whole graph>` checks them.
Stored xz-compressed. `lowbridge-cells skeleton <cells dir> <out>` writes it. It is made again with every new cell set and ships in the app (`MapAssets/us-highways.lbsk.xz`), next to `cell-components.json`.

## What the Swift reader needs (WW-7)

- xz decode of a whole cell into memory, and the JSON header (`JSONSerialization`).
- `dv` decode (a loop over bytes) for four arrays; `raw` arrays are read with unaligned loads at `offset` (the offsets are 16-aligned
  relative to the end of the header; Swift copies out with `loadUnaligned`).
- Everything else is the `.graph` layout cut by cell, so the join writes the same sections the engine's `Graph` reads (NODES, EDGES with the
  32-byte record, reverse CSR, EDGE_ATTRS, LANES, CONDITIONALS, WEEK_MASKS, TURN_RESTRICTIONS built from the keys, FEATURES, STRINGS, METADATA
  from `meta`) and the search, maneuvers, lanes, signs and horizon code do not change.

## Not in v1

- Inbound border table: a one-way road that enters a loaded cell from an unloaded cell is not visible. The corridor loads the neighbours, so
  it matters only at the edge of what is loaded.
- Delta coding of way ids and labels (measured: no smaller after xz, `results/ww/WW-6.md`), a coarser shape-point grid (changes the geometry).
