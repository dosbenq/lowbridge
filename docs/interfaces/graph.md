# Road graph file format (`.graph`)

**Status: v1.4** (1.4, LB-082, changes how the `lanes` field is derived and adds `EDGE_ATTRS.both_ways` in formerly reserved bytes: 1.0 to 1.3 readers load 1.4 files unchanged; 1.3 adds the optional `CURVATURE`, `GRADIENT` and `GRADIENT_INDEX` sections, LB-044, additive; 1.1 adds the optional `LABEL_SIGNS` section, LB-026; 1.2 adds the optional `FEATURES` section,
the mph flag on edges and the unit of conditional speed limits, LB-039. 1.2 is the "graph v2" of LB-039: every change is
additive, so no major bump was needed and 1.0 / 1.1 readers load 1.2 files unchanged). Contract between the graph builder (Python, LB-010) and the route engine
(Swift, LB-011 onward). The stage 0 prototype `graph.bin` (`"LBG1"`, LB-003) is a different,
throwaway format; readers must reject it.

## Goals

- One file per region (`data/<region>.graph`), built offline from a Geofabrik extract.
- Loads by memory-mapping: every section is a flat array of fixed-size little-endian records,
  so Swift can read it with `UnsafeRawBufferPointer` and no parsing step.
- Carries everything routing, restrictions, maneuvers and lane guidance need. Costs from live
  traffic or ML are **not** in this file (see "Cost overlays").

## Conventions

- **Byte order:** little-endian for every integer and float.
- **Alignment:** every section starts at an offset that is a multiple of 16. Padding bytes are 0.
- **Coordinates:** WGS84, stored as `int32` in units of 1e-7 degree (`lat_e7`, `lon_e7`),
  about 1 cm. Not float32, which loses up to about 1 m at North Carolina's longitudes.
- **Ids:** node ids are `0..node_count-1`, edge ids are `0..edge_count-1` in forward CSR order.
  `0xFFFFFFFF` (`NONE`) means "no value" in any `u32` reference field.
- **Restriction units:** height, width, length in whole **centimetres** (`u16`); weights in units
  of **10 kg** (`u16`, max 655.35 t). `0` means "no restriction tagged". The builder converts
  imperial tags (`12'4"`, `13 ft`, `7.5 st`) and **rounds toward caution**: limits round down.
- **Strings:** UTF-8, referenced by byte offset into the `STRINGS` section. Each string is a
  `u16` length followed by that many bytes. Offset 0 holds the empty string (`00 00`).

## File layout

```
+---------------------------+  offset 0
| Header (32 bytes)         |
+---------------------------+  offset 32
| Section table             |  section_count x 32 bytes
+---------------------------+
| Sections, each 16-aligned |
+---------------------------+
```

### Header (32 bytes)

| Offset | Size | Type | Field | Notes |
|---|---|---|---|---|
| 0 | 4 | `char[4]` | magic | `"LBGR"` (`4C 42 47 52`) |
| 4 | 2 | `u16` | version_major | `1`. Bumped when any existing layout changes; readers reject a different major. |
| 6 | 2 | `u16` | version_minor | `3` (`2` from LB-039, `1` from LB-026, `0` before). Bumped when sections or enum values are added; readers accept any minor. |
| 8 | 4 | `u32` | section_count | entries in the section table |
| 12 | 4 | `u32` | node_count | `n` |
| 16 | 4 | `u32` | edge_count | `m`, directed edges |
| 20 | 4 | `u32` | flags | bit 0: nodes are in Morton (Z-curve) order. Others 0. |
| 24 | 8 | `u64` | file_size | total bytes, for truncation checks |

### Section table entry (32 bytes)

| Offset | Size | Type | Field | Notes |
|---|---|---|---|---|
| 0 | 4 | `u32` | id | section id, table below |
| 4 | 4 | `u32` | record_size | bytes per record; `0` for blobs (`STRINGS`, `METADATA`) |
| 8 | 8 | `u64` | offset | from file start, multiple of 16 |
| 16 | 8 | `u64` | length | bytes, excluding padding; a multiple of `record_size` |
| 24 | 4 | `u32` | crc32 | CRC-32 (IEEE, as zlib) of the section bytes |
| 28 | 4 | `u32` | reserved | 0 |

Readers ignore unknown section ids. A file missing a **required** section is invalid.

### Sections

| Id | Name | Req. | Record size | Count | Content |
|---|---|---|---|---|---|
| 1 | `NODES` | yes | 8 | n | node coordinates |
| 2 | `NODE_FLAGS` | yes | 2 | n | per-node flags |
| 3 | `FWD_FIRST_OUT` | yes | 4 | n + 1 | forward CSR offsets |
| 4 | `EDGES` | yes | 32 | m | forward edges, sorted by source |
| 5 | `REV_FIRST_IN` | yes | 4 | n + 1 | reverse CSR offsets |
| 6 | `REV_EDGES` | yes | 8 | m | incoming edges, sorted by target |
| 7 | `EDGE_ATTRS` | yes | 32 | any | deduplicated restriction and lane attributes |
| 8 | `LABELS` | yes | 16 | any | deduplicated names and signs |
| 9 | `LANES` | yes | 2 | any | turn-lane indications |
| 10 | `GEOMETRY` | yes | 8 | any | shape points between nodes |
| 11 | `CONDITIONALS` | yes | 24 | any | conditional restrictions |
| 12 | `WEEK_MASKS` | yes | 84 | any | weekly time windows |
| 13 | `TURN_RESTRICTIONS` | yes | 12 | any | banned edge sequences |
| 14 | `RESTRICTION_EDGES` | yes | 4 | any | edge ids used by turn restrictions |
| 15 | `STRINGS` | yes | 0 | blob | string pool |
| 16 | `EDGE_WAY_IDS` | yes | 8 | m | OSM way id per edge (`u64`) |
| 17 | `NODE_OSM_IDS` | no | 8 | n | OSM node id per node (`u64`) |
| 18 | `METADATA` | yes | 0 | blob | UTF-8 JSON, see "Metadata" |
| 19 | `LABEL_SIGNS` | no (1.1) | 8 | same as `LABELS` | more signpost text, parallel to `LABELS` |
| 20 | `FEATURES` | no (1.2) | 12 | any | signs, signals and hazards along edges, sorted by edge |
| 22 | `CURVATURE` | no (1.3) | 1 | same as `GEOMETRY` | signed curvature at each shape point |
| 23 | `GRADIENT` | no (1.3) | 1 | any | slope of each 50 m step of every edge, absent without elevation data |
| 24 | `GRADIENT_INDEX` | no (1.3) | 4 | ceil(m / 64) | first `GRADIENT` step of every 64th edge, present with `GRADIENT` |

Id 21 is unused.

Empty sections are still listed, with `length` 0.

## Records

### `NODES` (8 bytes)

| Offset | Type | Field |
|---|---|---|
| 0 | `i32` | lat_e7 |
| 4 | `i32` | lon_e7 |

A graph node is an intersection or a way end (an OSM node shared by two or more kept ways, or
the end of a way), as in LB-003. Points in between are shape points in `GEOMETRY`.

### `NODE_FLAGS` (`u16`)

| Bit | Meaning |
|---|---|
| 0 | `highway=traffic_signals` |
| 1 | `highway=stop` |
| 2 | `highway=give_way` |
| 3 | `highway=mini_roundabout` |
| 4 | barrier that motor vehicles cannot pass (edges through it are not built) |
| 5-15 | reserved, 0 |

### Forward CSR: `FWD_FIRST_OUT` and `EDGES`

The outgoing edges of node `u` are `EDGES[FWD_FIRST_OUT[u] ..< FWD_FIRST_OUT[u+1]]`.
`FWD_FIRST_OUT[n] == m`.

`EDGES` record (32 bytes). One record per **direction** of travel: a two-way road is two edges.

| Offset | Size | Type | Field | Notes |
|---|---|---|---|---|
| 0 | 4 | `u32` | target | node id |
| 4 | 4 | `u32` | weight_ms | base (free-flow) travel time in ms, `round(length / speed)`, min 1 |
| 8 | 4 | `u32` | length_dm | length in decimetres along the shape |
| 12 | 4 | `u32` | geom_first | index of first shape point in `GEOMETRY`, or `NONE` |
| 16 | 4 | `u32` | attr | index into `EDGE_ATTRS`; `0` is the all-empty record |
| 20 | 4 | `u32` | label | index into `LABELS`; `0` is the all-empty record |
| 24 | 2 | `u16` | geom_count | number of shape points, excluding both end nodes |
| 26 | 2 | `u16` | flags | table below |
| 28 | 1 | `u8` | road_class | enum below |
| 29 | 1 | `u8` | speed_kmh | speed behind `weight_ms`, rounded; display and ML feature only |
| 30 | 2 | `u16` | reserved | 0 |

The full polyline of an edge is `source node, shape points, target node`. Shape points are
stored once per road piece and shared by both directions: with flag bit 0 set, read the
`geom_count` points from `geom_first` in reverse order.

Edge `flags`:

| Bit | Meaning |
|---|---|
| 0 | shape points are stored in the opposite direction (read reversed) |
| 1 | `_link` road (ramp, slip road) |
| 2 | roundabout (`junction=roundabout/circular`) |
| 3 | toll |
| 4 | ferry (`route=ferry`; built from LB-052: car ferries only, i.e. `motorcar`, `motor_vehicle` or `vehicle` is `yes`/`designated`/`permissive`; `road_class` 255, two-way). **Time (LB-101):** `weight_ms` is the crossing time plus a boarding wait. The crossing is `length / speed_kmh`, where the speed is the OSM `duration=*` of the ferry way spread over its whole length (`HH:MM[:SS]`, ISO `PT..` or bare minutes; used when it gives 2 to 60 km/h), else 12 km/h. The wait is a fixed 20 min (waiting for the next sailing plus loading) added **once per boarding**: to the edge that leaves the way's start (forward) or end (backward), not to the other edges a way is split into. No format change: older graphs simply have no wait |
| 5 | tunnel |
| 6 | bridge |
| 7 | speed from a `maxspeed` tag (else from the road-class default) |
| 8 | `attr` has any vehicle restriction (fast check: when 0, skip the restriction filter) |
| 9 | `attr` has conditionals |
| 10 | way has an `oneway` tag or implied one-way (no edge exists the other way) |
| 11 | (1.2) the `maxspeed` behind bit 7 is in mph: explicit `mph`, or a bare number in a country whose bare numbers are mph. The posted value is `round(speed_kmh / 1.609344)`, exact for every whole mph from 5 to 93. Files before 1.2 leave it 0: readers then take the unit from `METADATA.country` (mph in US, GB, LR, MM) |
| 12-15 | reserved, 0 |

`road_class`: `0` motorway, `1` trunk, `2` primary, `3` secondary, `4` tertiary,
`5` unclassified, `6` residential, `7` living_street, `8` service, `9` track, `255` other.
Which classes are kept is the builder's policy (LB-010), not part of this format.

### Reverse CSR: `REV_FIRST_IN` and `REV_EDGES`

Incoming edges of node `v` are `REV_EDGES[REV_FIRST_IN[v] ..< REV_FIRST_IN[v+1]]`, used by the
backward half of a bidirectional search. `REV_EDGES` record (8 bytes):

| Offset | Type | Field | Notes |
|---|---|---|---|
| 0 | `u32` | source | node id the edge leaves from |
| 4 | `u32` | edge | id of the same edge in `EDGES`; read weight and attributes there |

### `EDGE_ATTRS` (32 bytes)

Records are deduplicated: most edges point at record 0 (no restrictions, no lanes).
Attributes are **per direction**: the builder resolves `:forward` / `:backward` suffixes.

| Offset | Size | Type | Field | Source tags (most restrictive wins) |
|---|---|---|---|---|
| 0 | 2 | `u16` | maxheight_cm | `maxheight`, `maxheight:physical`, and `maxheight` on a node inside the edge |
| 2 | 2 | `u16` | maxwidth_cm | `maxwidth`, `maxwidth:physical` |
| 4 | 2 | `u16` | maxlength_cm | `maxlength` |
| 6 | 2 | `u16` | maxweight_10kg | `maxweight` (all vehicles) |
| 8 | 2 | `u16` | maxweight_hgv_10kg | `maxweight:hgv`, `maxweightrating:hgv` (heavy goods vehicles only) |
| 10 | 2 | `u16` | maxaxleload_10kg | `maxaxleload` |
| 12 | 2 | `u16` | access | bit field below |
| 14 | 1 | `u8` | lanes | lanes in this direction, excluding a shared centre turn lane (`lanes:both_ways`); `0` unknown. Derivation below |
| 15 | 1 | `u8` | turn_lane_count | entries in `LANES`; `0` none |
| 16 | 4 | `u32` | turn_lane_first | index into `LANES`, or `NONE` |
| 20 | 4 | `u32` | cond_first | index into `CONDITIONALS`, or `NONE` |
| 24 | 2 | `u16` | cond_count | |
| 26 | 1 | `u8` | both_ways | `lanes:both_ways`: lanes shared by both directions (centre turn lane), 0 on one-way edges and when untagged. 1.4; 0 in older files |
| 27 | 5 | | reserved | 0 |

`access` bits:

| Bit | Meaning | Tags |
|---|---|---|
| 0 | heavy goods vehicles banned | `hgv=no` |
| 1 | heavy goods vehicles: destination only | `hgv=destination/delivery` |
| 2 | all motor vehicles: destination only | `access`, `motor_vehicle`, `motorcar` `=destination` |
| 3 | articulated trucks banned | `hgv_articulated=no` |
| 4 | hazardous material banned | `hazmat=no` |
| 5 | truck route | `hgv=designated` |
| 6-15 | reserved, 0 |

A maxheight or other limit that comes from `maxheight=none` / `default` / unparseable text is
stored as `0` and does not set flag bit 8. The builder writes a count of unparseable values to
`METADATA`.

### Lanes per direction (1.4, LB-082)

One-way edges use `lanes:forward/backward` of their direction, else `lanes`. A two-way way with only a total `lanes` is split
per direction by the builder (`engine.build.tags.split_lanes`), following the OSM wiki (`Key:lanes`: `lanes` is the total, an even total
is allocated evenly, `lanes:both_ways` is a shared centre lane that counts in the total):

1. Both `lanes:forward` and `lanes:backward` tagged: used as tagged.
2. One tagged: the other direction is `lanes` - tagged - `lanes:both_ways` (unknown, 0, if that is below 1 or `lanes` is missing).
3. Neither tagged: `rest = lanes - lanes:both_ways`. An even `rest` of 2 or more splits evenly.
4. Odd `rest`: the entry counts of `turn:lanes:forward/backward` are evidence. A direction whose count is between 1 and `rest - 1` takes it and the
   other direction gets the remainder; when both are tagged they must add up to `rest`.
5. Odd `rest` with no evidence: both unknown (0). Either split is a guess, and a wrong count is worse for lane guidance than none.

`both_ways` stores the shared centre lane count so a reader can place the way in the middle of all lanes: left of this direction's lanes lie the
opposite direction's lanes and the centre lane(s).

Example: `lanes=5` and `turn:lanes:forward=left|through` gives 2 forward and 3 backward. Before 1.4, an odd total gave 0 in both directions
and one tagged direction gave the other `lanes / 2`.

### `LANES` (`u16` per lane)

`turn:lanes` (or `turn:lanes:forward/backward`) for one direction, **left to right as seen by
the driver**, one entry per lane. Bit mask of indications:

| Bit | Value | Bit | Value |
|---|---|---|---|
| 0 | `through` | 6 | `sharp_right` |
| 1 | `left` | 7 | `reverse` |
| 2 | `slight_left` | 8 | `merge_to_left` |
| 3 | `sharp_left` | 9 | `merge_to_right` |
| 4 | `right` | 10 | `none` (empty or explicit `none`) |
| 5 | `slight_right` | 15 | unknown value present |

`left;through` is `0x0003`. If `turn_lane_count` and `lanes` disagree, `turn_lane_count`
wins for guidance.

### `LABELS` (16 bytes)

| Offset | Type | Field | Tag |
|---|---|---|---|
| 0 | `u32` | name | `name` (string offset) |
| 4 | `u32` | ref | `ref`, e.g. `I 40;US 15` |
| 8 | `u32` | destination | `destination` (or the per-direction variant), for signposts |
| 12 | `u32` | exit_ref | exit number of the node the ramp leaves from: `ref` of a `highway=motorway_junction` node, or `junction:ref` (since 1.1; 1.0 builds read only `junction:ref`, which North Carolina does not use) |

`0` (the empty string) means not tagged.

### `LABEL_SIGNS` (8 bytes, optional, v1.1)

Record `i` extends `LABELS[i]`; the section has exactly as many records as `LABELS`.

| Offset | Type | Field | Tag |
|---|---|---|---|
| 0 | `u32` | destination_ref | `destination:ref` (or the per-direction variant), e.g. `I 885 North;NC 147` |
| 4 | `u32` | destination_street | `destination:street` (or the per-direction variant) |

A reader that finds no `LABEL_SIGNS`, or one whose count differs from `LABELS`, treats both fields as empty
(a 1.0 file). Writers from 1.1 on always write it.

### `FEATURES` (12 bytes, optional, v1.2)

Point features from OSM nodes, placed on the directed edges they affect. Records are sorted by `edge`, then `frac`,
so a reader binary-searches an edge's run. A 1.0 / 1.1 file has no such section: no features.

| Offset | Size | Type | Field | Notes |
|---|---|---|---|---|
| 0 | 4 | `u32` | edge | edge id |
| 4 | 4 | `u32` | detail | string offset: the tag value worth showing (below), or `0` |
| 8 | 2 | `u16` | frac | position along the edge in its direction of travel, `0..65535` = start..end |
| 10 | 1 | `u8` | type | enum below |
| 11 | 1 | `u8` | dir | `0` direction not tagged, `1` tagged for this direction, `2` all directions |

| `type` | Name | Tags | `detail` | `dir` when untagged |
|---|---|---|---|---|
| 1 | stop | `highway=stop`, direction from `direction` | `stop` (`all` = all-way stop, `dir` 2; `minor`) | 0 |
| 2 | give_way | `highway=give_way`, `direction` | | 0 |
| 3 | traffic_signals | `highway=traffic_signals`, `traffic_signals:direction` | `traffic_signals` value | 2 |
| 4 | level_crossing | `railway=level_crossing` | `crossing:barrier` | 2 |
| 5 | traffic_calming | `traffic_calming=*` (not `no`) | its value, e.g. `hump`, `table` | 2 |
| 6 | hazard | `hazard=*`, `direction` | its value, e.g. `animal_crossing` | 0 |
| 7 | speed_camera | `highway=speed_camera` on the road, `direction`; or the `from` (else `device`) node of a `type=enforcement` relation with `enforcement=maxspeed/average_speed` | `maxspeed` tag as written | 0 |

Placement:

- A node **inside** an edge (a shape point) is recorded on both directed edges of that road piece (one if one-way), at
  its fraction along each.
- A node that **is** a graph node (a junction or a way end) is recorded at `frac` 65535 on every edge that **enters**
  it, never on the edges leaving it, so a route meets it once.
- `direction=forward` / `backward` (or `traffic_signals:direction`) is relative to the way the node is on: the record
  is written only on edges that travel that way along their own way (`dir` 1). `both` / `all` give `dir` 2. Compass
  values (`N`, `45`) are not used and count as untagged.
- Off-road nodes (a `highway=speed_camera` beside the road) lie on no edge and are dropped. Ways tagged
  `traffic_calming` or `hazard` are not read.
- `METADATA.counts` has `feature_<type>` (nodes read) and `feature_stop|give_way_direction_<f|b|all|untagged>`.

How the engine reads `dir` 0 is route.md's ("Road features"); the file does not guess.

Vehicle limits (height, width, length, weight, axle load) are edge attributes already (`EDGE_ATTRS`, per direction),
and posted speed limits are `speed_kmh` with flag bits 7 and 11 plus `CONDITIONALS` key 7; neither is repeated here.

### `CURVATURE` (1 byte, optional, v1.3)

One `i8` per `GEOMETRY` record, same index: the curvature of the road at that shape point, in the order the shape
is **stored** (the drawn direction of the way). An edge with flag bit 0 (reversed) reads its points in reverse order
and **negates** the sign; the result is in travel order. Positive = the road curves to the right of travel, negative =
left. Edges with no shape points have no value (read as straight; a bend exactly at a graph node is a junction, not a
curve). End nodes carry no value: a reader holds the nearest shape point's value to the edge ends.

Code `c` is a log scale of `1 / radius`: `0` = straighter than a 1000 m radius, else
`|curvature| = (1/1000) * 100^((|c| - 1) / 126)` per metre, so `|c|` 1 is a 1000 m radius, 64 about 100 m, and 127 a
10 m radius (the largest; tighter bends saturate). Steps are 3.7 %, so a radius is good to about 2 %. The value is
the circle through the points 30 m behind, at and 30 m ahead of the shape point on the OSM polyline (resampled every
10 m), averaged over three samples (30 m). Radii above about 300 m are therefore approximate: one metre of position
noise in OSM shifts a 30 m chord by about 1 m. The profile is computed on the whole OSM way, so it runs through graph
nodes inside a way and stops at its ends.

A curve warning (LB-045) takes the run of one sign over the shape points, the smallest radius in it (the apex), and its
start and end from the shape point coordinates. This file does not store a speed advice.

### `GRADIENT` and `GRADIENT_INDEX` (optional, v1.3)

Both sections are omitted when the builder had no elevation data; then every gradient is unknown
(`METADATA.elevation.available` is `false`). Elevation: AWS Terrain Tiles (terrarium, zoom 12, about 31 m per pixel;
3DEP, SRTM, GMTED2010 courtesy of USGS), sampled every 30 m along the OSM way, bilinear.

`GRADIENT` holds `i8` steps for **every directed edge** (each direction separately, in **travel order**; no flag
handling). Edge `e` has `max(1, ceil(length_dm / 500))` steps, the last one covering what is left of the edge. Step
`j` covers `50 j` to `50 (j + 1)` m along the edge. The value is the slope, in units of 0.5 %, over a 150 m window
centred on the step's centre (shifted to stay inside the way, at least 40 m long), positive = uphill in the direction
of travel; `-128` = unknown (a missing elevation tile, or a way shorter than 40 m). On a bridge or tunnel (`bridge` /
`tunnel` way) the terrain is not the road: the value is the straight slope between the way's end points (unknown if the
way is under 150 m). Values are clipped to +-63.5 %.

To find edge `e`'s first step, take `GRADIENT_INDEX[e / 64]` and add the step counts of the edges from `e - e % 64` up
to `e - 1`. The elevation is 31 m cells of bare earth with a vertical error of a few metres, so single steps are good
to about +-2 %; treat the sequence, not one step, as the gradient (the 150 m window already does).

### `GEOMETRY` (8 bytes)

Same layout as `NODES`: `i32 lat_e7, i32 lon_e7`.

### `CONDITIONALS` (24 bytes)

One record per rule of a `*:conditional` tag, e.g.
`hgv:conditional=no @ (Mo-Fr 07:00-09:00)` or `maxweight:conditional=10 @ (wet)`.
A rule **applies** when its time window (if any) contains the evaluation time **and** its
vehicle condition (if any) holds. When it applies, its value replaces the base value of `key`.

| Offset | Size | Type | Field | Notes |
|---|---|---|---|---|
| 0 | 1 | `u8` | key | enum below |
| 1 | 1 | `u8` | vehicle_cond | `0` none, `1` weight >, `2` length >, `3` width >, `4` height >, `5` axles > |
| 2 | 1 | `u8` | parse | `0` fully parsed, `1` partly unparsed (see below) |
| 3 | 1 | `u8` | timezone | index into `METADATA.timezones` |
| 4 | 4 | `u32` | value | for access keys: `0` no, `1` destination, `2` yes; for limits: cm, 10 kg or km/h |
| 8 | 4 | `u32` | vehicle_threshold | same units as `vehicle_cond`; axles as a count |
| 12 | 4 | `u32` | week_mask | index into `WEEK_MASKS`, or `NONE` for "any time" |
| 16 | 4 | `u32` | raw | string offset of the original tag value, for warnings and debugging |
| 20 | 1 | `u8` | unit | (1.2) key `7` only: `1` when the rule's speed was given in mph (display in mph), else `0`. `value` stays km/h |
| 21 | 3 | | reserved | 0 |

`key`: `0` access (all motor vehicles), `1` hgv, `2` hgv_articulated, `3` maxweight,
`4` maxweight_hgv, `5` maxheight, `6` maxlength, `7` maxspeed.

**Unparsed conditions:** anything not expressible here (public holidays, dates, `wet`,
`sunrise`) is stored with `parse = 1` and `week_mask = NONE`, so the engine treats it as
**always applying**. Unknown data may only make a route more cautious, never open a road. The
engine reports a `conditional_assumed` warning when such a rule changes the route.

### `WEEK_MASKS` (84 bytes)

672 bits: 7 days x 96 quarter-hours, in the **local time** of the rule's timezone.
Bit `i` is byte `i / 8`, bit `i % 8`; `i = day * 96 + quarter`, Monday is day 0, quarter 0 is
00:00-00:15. Times are rounded outward to the quarter hour (cautious).

### `TURN_RESTRICTIONS` (12 bytes) and `RESTRICTION_EDGES` (`u32`)

Each record bans driving the exact edge sequence
`RESTRICTION_EDGES[first ..< first + count]`. A via-node restriction has `count = 2`
(from, to); a via-way restriction has `count >= 3`. The builder turns `only_*` relations into
the equivalent set of bans. U-turn policy is the engine's, not the file's.

| Offset | Size | Type | Field | Notes |
|---|---|---|---|---|
| 0 | 4 | `u32` | first | index into `RESTRICTION_EDGES` |
| 4 | 1 | `u8` | count | edges in the sequence, at least 2 |
| 5 | 1 | `u8` | applies_to | `0` all motor vehicles, `1` hgv only (`restriction:hgv`) |
| 6 | 2 | `u16` | except | bit 0 hgv, bit 1 bus, bit 2 delivery (`except=` tag) |
| 8 | 4 | `u32` | cond | index into `CONDITIONALS` for `restriction:conditional`, or `NONE` (always) |

Records are sorted by the first edge id, so the engine can binary-search "restrictions
starting at edge e".

### `STRINGS`

Blob: concatenation of `u16 length, bytes`. Strings are deduplicated.

### `METADATA`

UTF-8 JSON object. Required keys:

```json
{
  "format": "lowbridge-graph",
  "version": "1.4",
  "region": "north-carolina",
  "source": "north-carolina-latest.osm.pbf",
  "source_md5": "7d0015fe650e7b8afb6d10fb4a720734",
  "osm_timestamp": "2026-12-14T21:21:00Z",
  "built_at": "2026-12-15T10:00:00Z",
  "builder": "engine.build 0.1.0",
  "bbox": [-84.33, 33.84, -75.46, 36.59],
  "country": "US",
  "timezones": ["America/New_York"],
  "default_speeds_kmh": {"motorway": 105, "residential": 40},
  "counts": {"unparsed_limits": 71, "unparsed_conditionals": 12}
}
```

`bbox` is `[min_lon, min_lat, max_lon, max_lat]`. 1.3 adds `elevation`: `{"available": false}` when the build had no
elevation tiles (no `GRADIENT` sections), else `{"source", "requested", "tiles", "downloaded_bytes"}` (tiles needed
by the road network, tiles found; the gap reads as unknown gradient).

### Speed units and country defaults (builder policy, LB-019)

The builder works per country (`--country US|DE|IN|GB`, else detected when the **whole** header bbox lies
inside one coarse country box in `engine/build/country.py`; anything else, such as Canada, Mexico, Ireland or
Austria, or no header bbox, is an error asking for `--country`). The detected country is logged to stderr and
stored in `METADATA.country`; the default conditional-time zone follows it (`--timezone` overrides). `maxspeed` is parsed as follows:

- Explicit units win: `km/h`, `mph`, `knots` (1.852 km/h). Values outside 5-150 km/h are treated as untagged.
- A bare number is km/h ([Key:maxspeed](https://wiki.openstreetmap.org/wiki/Key:maxspeed): "By default,
  values will be interpreted as kilometers per hour"), except in US, GB, Liberia and Myanmar where it is read as
  mph (the wiki's [Default speed limits](https://wiki.openstreetmap.org/wiki/Default_speed_limits) lists those
  countries in mph; reading bare US numbers as mph is the long-standing mapping convention, not a wiki rule).
  `--bare-speed mph|kmh` overrides this.
- Implicit zone values are resolved only where the wiki gives a number: `DE:urban` 50, `DE:rural` 100,
  `IN:urban` 70, `IN:rural` 70, `IN:motorway` 120. Zones the wiki documents as `none` or `walk` (`DE:motorway`,
  `DE:living_street`) and any other `XX:zone` value count as untagged and get the class default.

Defaults for untagged roads, by road class (speed in the country's own unit; the bit-7 flag stays 0):

| Class | US (mph) | GB (mph) | DE (km/h) | IN (km/h) |
|---|---|---|---|---|
| motorway | 65 | 70 | 130 | 120 |
| trunk | 55 | 60 | 100 | 70 |
| primary | 45 | 50 | 80 | 70 |
| secondary | 45 | 40 | 70 | 60 |
| tertiary | 35 | 30 | 60 | 50 |
| unclassified | 35 | 30 | 50 | 40 |
| residential | 25 | 30 | 30 | 30 |
| living_street | 10 | 10 | 7 | 10 |
| service | 15 | 15 | 20 | 15 |
| `_link` motorway / trunk / primary / secondary / tertiary | 45/35/30/30/25 | 40/40/30/30/30 | 60/50/50/50/40 | 50/40/40/40/30 |

Sources: the DE motorway (advisory 130), DE rural 100 and urban 50 anchors, IN motorway 120 and urban/rural 70,
and GB motorway 70 / restricted 30 are from the OSM wiki [Default speed limits](https://wiki.openstreetmap.org/wiki/Default_speed_limits)
and Key:maxspeed. The wiki gives only urban/rural/motorway columns, so the per-class values are the builder's
estimate of typical free-flow limits (a blend of urban and rural) and are not authoritative. The US column is
unchanged from LB-010. `METADATA.default_speeds_kmh` records the table used, rounded to km/h.

## Cost overlays (not in this file)

The turn and intersection cost model (LB-197, [costs.md](costs.md)) is computed by the engine from this file at load time
and needs no section of its own: junction controls from `FEATURES` (`NODE_FLAGS` bits 0-2 on files before 1.2), turn
angles from node and `GEOMETRY` coordinates, junctions from the CSR (a node with 3 or more distinct neighbours), and the
driving side from `METADATA.country`.

Live traffic and learned (ML) travel times are separate files keyed by edge id: a `u32`
`weight_ms` per edge for the same `graph` (matched by its `METADATA` `source_md5` and
`built_at`). The base `weight_ms` above is the fallback. That overlay format is defined by the
story that first needs it.

## Example: one edge, byte by byte

South Gregson Street northbound (way 165260269, one-way, 2 lanes, `maxheight=12'4"`,
`turn:lanes=through|through;right`), suppose edge 1000 from node 500 to node 501, 180 m long
at 25 mph (40 km/h), 3 shape points stored forward, attribute record 7, label record 42:

```
EDGES[1000]:
  F5 01 00 00   target       501
  EA 3E 00 00   weight_ms    16106   (180 m / 11.176 m/s, in ms, rounded)
  08 07 00 00   length_dm    1800
  10 27 00 00   geom_first   10000
  07 00 00 00   attr         7
  2A 00 00 00   label        42
  03 00         geom_count   3
  80 05         flags        0x0580 = speed tagged (7) | has restriction (8) | oneway (10)
  03            road_class   secondary
  28            speed_kmh    40
  00 00         reserved

EDGE_ATTRS[7]:
  77 01         maxheight_cm   375   (12'4" = 375.92 cm, rounded down)
  00 00 ...     other limits   0
  00 00         access         0
  02            lanes          2
  02            turn_lane_count 2
  xx xx xx xx   turn_lane_first -> LANES: 01 00 (through), 11 00 (through;right)
  FF FF FF FF   cond_first     NONE
  00 00         cond_count     0
```
