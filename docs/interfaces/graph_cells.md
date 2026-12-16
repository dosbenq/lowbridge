# Graph cells (`.cell`): routing from fetched pieces of the road graph

**Status: design note from the WW-5 spike, prototype only.** Nothing in the app or the Swift engine reads cells yet. The prototype
(`scripts/ww/graph_cells.py`) cuts a `.graph` (docs/interfaces/graph.md) into cells and stitches the ones a trip needs. The measured
result is in `results/ww/WW-5.md`. Anything marked **open** is a decision the full cell system still has to take.

## Why

A whole-region `.graph` is 280 MB for North Carolina. For worldwide maps on demand the phone should fetch only the road data a
trip touches, the way it fetches map tiles. A cell is that unit.

## Two levels

| Level | Tile zoom | Edges inside | Size of a tile at NC's latitude | Used for |
|---|---|---|---|---|
| **local** | 10 | every edge of the `.graph` | about 31 km by 25 km | the start and the end of a trip, and the cells the route passes through |
| **highway** | 6 | edges with `road_class` up to a cutoff (primary, secondary or tertiary; the spike sweeps all three) | about 560 km by 460 km | the long middle of a trip |

A tile is the Web Mercator (slippy map) tile `z/x/y`, so the cell key is the tile key and any client can compute which cells
cover a point without a lookup table. The two levels are independent sets of files: a local cell never refers to a highway cell.
They meet only through shared nodes (below).

Only edges of one level are in that level's cells. A primary road is therefore in a local cell **and** in a highway cell; the
duplication is the price of fetching the highway level on its own.

## Which cell owns what

- A node belongs to the cell whose tile contains its coordinates. A cell holds the nodes inside its tile that at least one of the
  level's edges touches.
- An edge belongs to the cell of its **source** node. Its geometry may leave the tile; it is stored in full with the edge.
- An edge whose target is in another cell is a **border edge**. It carries no local target index; the cell's **border table** names the
  target (below).

## Stable keys

Node ids in the `.graph` (`0..n-1`) change with every build. Cells therefore use OSM ids:

- **Node key:** the OSM node id (`NODE_OSM_IDS`, `u64`). The same node has the same key in a local cell, in a highway cell and in a
  neighbouring cell, which is what makes stitching a join on one column.
- **Edge key:** `(way id, source node key, target node key, ordinal)`. The first three are `EDGE_WAY_IDS` and the two end nodes.
  On the NC graph the three alone are **not** unique: 9,864 of 3,187,999 directed edges repeat an earlier key (the same way
  visiting the same two nodes twice, for example a loop road closing on itself). `ordinal` is 0 for the first edge of a key and counts up,
  in graph order, so the key is unique. It is stored per edge (`e_kord`, one byte). **Open:** the ordinal is only stable while the way's
  geometry in OSM does not change; a rebuild that splits that way differently renumbers it. Speed factors and live traffic keyed
  by edge key must tolerate a miss.
- Speed factors and traffic: a client looks them up by edge key. Because a key never mentions a cell, the same factor applies
  whichever level the edge was read from.

## Border table

Per cell, for each border edge: `b_edge` (index of the edge in the cell), `b_osm` (target node key) and `b_cell` (target's tile,
`x << 16 | y`). A search that reaches a border edge whose target key is among the loaded nodes continues. If not, `b_cell` says which cell
to fetch next; the prototype's stitcher drops the edge instead and lets its corridor loop decide what to fetch (below).

## Cell file

One file per cell, xz compressed, served at `<level>/<z>/<x>/<y>.cell.xz`. The prototype container is `b"LBCL"`, a JSON header
(`meta` and the array table), then 16-byte-aligned little-endian arrays. It is a spike format, not a contract: **open** whether the
real one should reuse the `.graph` section table (it is the same data cut by tile).

Arrays (all per cell, with local indices; strings and attribute tables are copied into the cell and renumbered, so a cell is
readable alone):

| Group | Arrays |
|---|---|
| nodes | `n_osm` (key), `n_latlon`, `n_flags` |
| edges | `first_out` (CSR over the cell's nodes), `e_tgt` (local node or `NONE`), `e_w` (`weight_ms`), `e_len`, `e_flags`, `e_rc`, `e_sp`, `e_way`, `e_kord`, `e_gf`/`e_gc` (shape points), `e_attr`, `e_label` |
| border table | `b_edge`, `b_osm`, `b_cell` |
| shape | `geom`, `curv`, `grad` (shape points, curvature and gradient of the cell's edges; the two directions of a road piece share one run of points as in `.graph`) |
| tables | `attrs` (`EDGE_ATTRS` rows used here), `labels` and `signs` (`LABELS`, `LABEL_SIGNS` rows used here), `strings` (a new pool) |
| rules | `feat` (`FEATURES` of the cell's edges, edge = local index), `tr_meta` and `tr_keys` (turn restrictions whose first edge is here, each edge named by its edge key) |

Not copied, because they total 14.5 KB for all of North Carolina: `LANES`, `CONDITIONALS`, `WEEK_MASKS`. A real cell must carry them
(renumbered the same way); at that size it does not move any number in the result.

**Turn restrictions that cross cells.** A restriction is stored in the cell of its first edge and names every edge by edge key, so the
engine can resolve it when all the cells it spans are loaded. If a later edge's cell is missing, the engine has to treat the restriction
as unknown, not as absent. **Open:** the prototype's router ignores restrictions (see the result file) so this is not exercised.

## Stitching

1. The stitcher loads the local cells around the start and the end of the trip (a ring around each) and every highway tile that
   overlaps the box around both points.
2. It joins them on node key into one graph. A border edge whose target key is not among the loaded nodes is dropped.
3. It routes. Then it loads the local cells the route passes through (and a ring around them), joins again and routes again,
   until the route stays inside cells it has.

The route found is exact **within what is loaded**. It differs from the whole-graph route only when the whole-graph route needs a road
that was not loaded: a local road in a cell the corridor never named, or a highway-level road below the cutoff. The result file counts each reason.
