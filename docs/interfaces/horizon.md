# Electronic horizon (`horizon`)

**Status: v1.1** (LB-042; LB-043 added the provider's values in "LB-043 provider" and clarified `trim`; LB-045 fills the profiles, see "LB-045 profiles", and aligns their field names with route.md: `speed_limit` and `road_feature` change, `restriction` gets `type`, `road_feature` loses `osm_node_id`). This is the contract between the horizon provider (Swift, built in LB-043, with
attributes from LB-045) and the code that reads it: free drive (LB-046), guidance and warnings (LB-047), and a
future CarPlay cluster. It is modelled on ADASIS v2 (see "Relation to ADASIS v2"), but it runs in one process
on a phone, so it drops the CAN bit-packing.

The horizon is the engine's forecast of the road ahead of the car. It is a tree of **paths** that starts at
the matched position. The path the car is on continues along the most probable road (the main path). The
likelier side roads at each junction are kept as **sub-paths**, so a turn switches branch rather than
rebuilding. Each path carries **profiles**: speed limit, road, lanes, curvature, gradient, road features and
restrictions, all given by offset along the path. With a route set, the route is the main path.

The Swift API mirrors this JSON one-to-one (`Codable`). JSON is the canonical form for tests, fixtures, replay
logs and the CLI.

## Conventions

- **Units** are SI and named in the field, as in [route.md](route.md): `_m` metres, `_mps` metres per second,
  `_deg` degrees, `_pct` percent, `_1pm` 1/metre. Display units (mph, feet) are the app's job, except where a
  posted sign value is carried as such (`speed_limit.posted`).
- **Offsets** (`offset_m`, `at_m`, `start_m`, `end_m`) are metres along a path from that path's origin, as
  numbers with 0.1 m precision in JSON. They **never wrap and never renumber**: trimming raises a path's
  `start_m`, and extending raises `end_m`. The distance from the car to anything on its path is always
  `at_m - position.offset_m`.
- **Path origin.** The first main path starts at a graph node behind the car (see "Lifecycle"). A sub-path
  starts at offset 0 at its junction node, which lies at `parent_offset_m` on the parent.
- **Ids.** `path_id` is a `u32` starting at 1, unique within a session and never reused, including across
  resets. Graph `edge` and `node` ids are valid only for the graph named in `meta.graph`. Each edge and
  junction also carries `osm_way_id` / `osm_node_id`, which stay valid across graph rebuilds (LB-048 keys
  junction choices on them). A road feature carries `osm_way_id` only, as in route.md: the graph's FEATURES section does not store node ids, and a
  feature that sits on a junction node is found at that junction.
- **Angles.** `turn_angle_deg` runs from -180 to 180. It is positive to the right, as a bearing change measured
  clockwise. `heading_deg` is 0-359, clockwise from true north.
- **Unknown** values are `null`. An omitted optional field also means "not set". A value is never guessed:
  untagged lanes are `null`, and gradient is `null` when no elevation data is on the device.
- **Probabilities** are numbers in 0-1.

## Configuration

The provider sends its configuration in `meta.config`. The defaults are:

| Field | Default | Meaning |
|---|---|---|
| `ahead_m` | 2000 | the main path is kept at least this far ahead of the car; it ends at the first node at or beyond that point |
| `trailing_m` | 100 | data is kept this far behind the car; position jitter backwards within it is allowed |
| `sub_path_m` | 500 | length of a sub-path, measured from its junction |
| `min_probability` | 0.10 | a sub-path is built only if its path `probability` (below) is at least this |
| `max_depth` | 2 | sub-path levels below the main path (1 = branches of the main path only) |

## Model

### Path

| Field | Type | Notes |
|---|---|---|
| `id` | int | `path_id` |
| `parent_id` | int | `null` for a root path |
| `parent_offset_m` | number | offset of the junction on the parent; `null` for a root |
| `probability` | number | probability that the car enters this path, given that it is on the main path now: the product of the branch `probability` values from the main path down to this path. `1.0` for the main path. Derived; the store recomputes it after any `update`. |
| `on_route` | bool | the path follows the active route (main path in route mode) |
| `route_offset_m` | number | route mode only: route distance from the snapped origin at this path's offset 0, so that `route_distance = offset_m + route_offset_m`. This links the horizon to `RouteTracker` progress. `null` otherwise. |
| `start_m`, `end_m` | number | the stretch held now; `start_m` rises as the path is trimmed |
| `end` | string | why the path ends at `end_m`: `open` (more will follow by `extend`), `dead_end`, `destination`, `region_edge` (end of the graph) |
| `edges` | list | `{edge, osm_way_id, start_m, length_m}` in order; `start_m` is the edge's offset on this path |
| `junctions` | list | junctions ahead of the path origin, by `offset_m` (below) |
| `profiles` | object | profile type -> profile (below) |

**Invariant: a path always continues along its most probable branch.** At every junction on a path, the
`continuation` branch has the highest `probability`, or it is the route branch in route mode. So "the most
probable road ahead" is simply the car's own path from `position.offset_m` on, and a consumer that only wants
the main path never has to walk the tree. A change that would break the invariant is sent as a `reset`, never
as an `update`.

### Junction

A junction is a graph node on the path with more than one way forward. The U-turn back onto the same road is
never listed.

| Field | Type | Notes |
|---|---|---|
| `offset_m` | number | on this path |
| `node`, `osm_node_id` | int | |
| `control` | string | `traffic_signals`, `stop`, `give_way` (facing this approach), `none`, or `null` if unknown (rules in "LB-045 profiles") |
| `approach_lanes` | object | `null` if the approach has no `turn:lanes`, or its way goes on past the junction. Otherwise `{lanes: [[indication, ...], ...], starts_at_m}`, left to right as seen by the driver, using the values from route.md "Lane guidance". `starts_at_m` is the path offset where the tagged way starts, clamped to `start_m`. |
| `branches` | list | every way forward, the continuation included (below) |

Branch:

| Field | Type | Notes |
|---|---|---|
| `continuation` | bool | `true` for exactly one branch: the one this path itself follows |
| `path_id` | int | the sub-path built for this branch; the path's own id for the continuation; `null` if no sub-path was built (below `min_probability`, beyond `max_depth`, or not allowed) |
| `edge`, `osm_way_id` | int | the first edge of the branch |
| `turn_angle_deg` | number | bearing out minus bearing in, normalised to -180..180 |
| `probability` | number | **conditional** on reaching this junction. The branches of a junction sum to 1, the continuation included. `0` when `allowed` is false. |
| `allowed` | bool | `false` for a turn banned by a turn restriction or by the vehicle's access rules (route.md) |
| `road_class` | string | graph road class name, e.g. `trunk` |
| `road` | string | display name as in route.md `road`; `""` if unnamed |
| `lane_indices` | list of int | indices into `approach_lanes.lanes` that can take this branch, by the route.md matching rules; `null` if none match or no lanes are tagged |
| `on_route` | bool | |

LB-043 sets the probabilities from road class, turn angle and continuity. LB-048 blends in learned counts.
This spec fixes only what they mean, not their values.

### Profiles

Each profile is `{kind, to_m, spots: [...]}`. `kind` comes from the type (table below) and is repeated in the
profile so that a reader can skip types it does not know. `to_m` is how far along the path this profile is
known. Beyond `to_m` the value is **not yet sent**, which is different from "unchanged" (ADASIS v2 calls this
the current length of the transmitted path, per profile). `to_m` can differ between profiles of one path: `curve`
stops at the start of a curve that is still open at the end of the path.

- **`step`:** a value holds from its spot's `at_m` until the next spot. The first spot is always at or before
  `start_m`, so the value is defined at every held offset, including right after a trim or a branch switch.
- **`linear`:** the value at an offset is interpolated between the spots on either side; before the first spot and
  after the last the value holds. Where either side is `null`, the value is `null`. A trim keeps the last spot at or before the new start.
- **`spot`:** an item at one offset, optionally with an extent `length_m`. Spots are listed in offset order. A trim drops the spots that
  end before the new start.

Field names are route.md's wherever route.md has the thing (`speed_limits`, `road_features`, "Lane guidance").

| Type | Kind | Spot fields | Source |
|---|---|---|---|
| `speed_limit` | step | `value` (the number on the sign, in force now; `null`: no posted limit), `unit` (`mph` / `km/h`), `limit_mps` (`value` in m/s, 0.1), `source` (`maxspeed` / `maxspeed:conditional` when an active rule set `value`; `null` with no value), `conditions` (every `maxspeed:conditional` rule, `{value, unit, when, active}` as route.md) | graph `speed_kmh` with edge flag bits 7 and 11, CONDITIONALS key 7 (LB-039) |
| `road` | step | `road_class`, `name`, `ref`, `road` (display), `link`, `roundabout`, `tunnel`, `bridge`, `toll` (bools) | `EDGES`, `LABELS` |
| `lanes` | step | `count` (lanes in the direction of travel, `null` unknown) | `EDGE_ATTRS.lanes` |
| `lane_change` | spot | `change` (`added` / `ends`), `side` (`left` / `right` / `null`), `from`, `to` (counts) | derived from `lanes` count changes |
| `curvature` | linear | `curvature_1pm`: signed, positive curving right, `0` straight; `null` unknown. Radius is `1 / abs(curvature_1pm)`. | `CURVATURE` (LB-044) |
| `gradient` | linear | `gradient_pct`: positive uphill in the direction of travel; `null` unknown | `GRADIENT` (LB-044) |
| `curve` | spot | `length_m`, `direction` (`left` / `right`), `radius_m` (the smallest in the curve), `apex_at_m`, `advisory_mps` | derived from `curvature` (LB-045) |
| `road_feature` | spot | `type` (`stop`, `give_way`, `traffic_signals`, `level_crossing`, `traffic_calming`, `hazard`, `speed_camera`), `length_m` (0), `location` (`{lat, lon}`), `applies_to` (`this_direction`, `all`, `unknown` as route.md), `detail`, `osm_way_id` | `FEATURES` (LB-039) |
| `restriction` | spot | `type` (`maxheight`, `maxwidth`, `maxlength`, `maxweight`, `maxweight_hgv`, `maxaxleload`), `length_m`, `value`, `unit` (`m` / `kg`), `blocks_vehicle` (bool, or `null` if the vehicle or its dimension is not known), `osm_way_id` | `EDGE_ATTRS` |

Features that only apply in the other direction are left out: the horizon is directional. A feature on a
junction node belongs to the path the car approaches on, not to the sub-paths. `speed_limit` and `road_feature` values are
route.md's `speed_limits` and `road_features` entries, cut into spots (route.md's own `restriction`-like entries are vehicle limits in
`road_features`; here they are the `restriction` profile). Unlike route.md, an edge with no posted limit is a spot with `value: null`, since a step profile has no gaps.

### Position

| Field | Type | Notes |
|---|---|---|
| `path_id` | int | the path the car is on. This is the **main path**. |
| `offset_m` | number | on that path |
| `edge`, `edge_offset_m` | int, number | graph edge and offset along it |
| `lat`, `lon` | number | the matched point |
| `heading_deg` | number | GPS course; `null` when standing still |
| `speed_mps` | number | |
| `accuracy_m` | number | horizontal accuracy of the fix |
| `match_confidence` | number | 0-1 from the map matcher; `null` if it gives none |
| `lane_index` | int | `null` in v1 (no lane-level positioning) |
| `time` | string | ISO 8601 time of the fix |

## Messages

The provider turns each GPS fix into an ordered list of messages. Every message carries the envelope fields
`horizon_version`, `epoch`, `seq` and `type`, next to its own fields. For example:

```json
{"horizon_version": "1.1", "epoch": 3, "seq": 812, "type": "trim", "cuts": [{"path_id": 7, "start_m": 1210.4}], "removed": [9]}
```

- `seq` rises by 1 for every message in a session. A store that sees a gap asks the provider to resync, and the
  provider answers with a `reset` and a full rebuild. In-process this does not happen, but replay logs and a
  future cluster link can drop messages.
- `epoch` rises by 1 with each `reset`. A message from an older epoch is ignored.

| `type` | Fields | Effect on the store |
|---|---|---|
| `reset` | `reason` | drop every path and the position |
| `meta` | `graph` (`region`, `osm_timestamp`, `built_at`, as route.md `meta.graph`), `country`, `driving_side`, `units` (display), `mode` (`free` / `route`), `config` | replace the metadata. Sent after every `reset`, and whenever one of these fields changes. |
| `path` | `path` (full path object) | add a path. A parent is always sent before its children. |
| `extend` | `path_id`, `end_m`, `end`, and appended `edges`, `junctions`, `profiles` (each `{to_m, spots}`) | append data. New spots have `at_m >= ` the profile's old `to_m`. New sub-paths follow as `path` messages. |
| `update` | `path_id`, then either `profile`, `from_m`, `to_m`, `spots` (replace that profile's spots in `[from_m, to_m)`; v1.1 provider: `speed_limit` only), or `junction_offset_m`, `branches` (replace the branches of that junction) | change data already sent: a conditional speed limit starts or ends, a probability is relearned. Must keep the invariant. |
| `position` | the position object | set the position |
| `branch_switch` | `from_path_id`, `to_path_id`, `junction_offset_m` (on `from`), `reason` (`turned`) | the car took the sub-path `to`, which is now the main path |
| `trim` | `cuts: [{path_id, start_m}]`, `removed: [path_id]` | raise `start_m` and drop what lies before it (a step profile keeps its last spot before the new start); delete the removed paths and all their descendants; when the main path is among those descendants (a branch switch removes the old parent), the main path and its own descendants stay. A main path whose parent is removed becomes a root: `parent_id` and `parent_offset_m` become `null` and `probability` becomes 1.0 |

The messages for one fix are always sent in this order: `branch_switch`, `position`, `trim`, `path` / `extend`,
`update`. The position is applied first, so a consumer reacting to it never waits on the rebuild.

**Snapshot.** The store's full state has one JSON form:
`{horizon_version, epoch, seq, meta, position, paths: [...]}`. Paths are listed parents first, with `seq` the
last message applied. Applying the messages after `seq` to a snapshot gives the next snapshot. Tests and
fixtures use snapshots; the worked example below is one.

## Lifecycle

1. **Create.** On a `reset`, the provider matches the car to an edge. The main path starts at that edge's
   source node, or may start at an earlier node if the source is less than `trailing_m` behind the car (LB-043
   always uses the source node). The provider
   grows the path along the most probable branch until it passes `position + ahead_m`, and builds sub-paths at
   each junction whose path `probability` is at least `min_probability`, down to `max_depth`. Each sub-path is
   `sub_path_m` long and also follows its own most probable branches. It sends `reset`, `meta`, the `path`
   messages and then a `position`.
2. **Extend.** When the car moves, the provider extends the main path back to `ahead_m` and adds sub-paths for
   the new junctions. Sub-paths are not extended until they become the main path.
3. **Trim.** Everything more than `trailing_m` behind the car is cut. A sub-path whose junction is cut is
   removed, because the car can no longer reach it.
4. **Branch switch.** The matcher puts the car on sub-path `P` just past its junction. The provider sends
   `branch_switch`, then a `position` on `P`, then a `trim` that removes the old parent (and with it every
   sibling branch). `P` keeps its id and offsets. It becomes the main path, and is extended to `ahead_m` with
   sub-paths of its own. Nothing already built for `P` is rebuilt.
5. **Reset.** The provider sends `reset` with one of these reasons, then rebuilds from step 1:

| `reason` | When |
|---|---|
| `start` | the provider starts, or a store asks to resync |
| `off_horizon` | the car is matched to a road that is not on any path, for example a branch with `path_id: null` |
| `no_match` | the car cannot be matched to a road, for example off-road or in a car park; no paths until it can be |
| `jump_back` | the matched offset falls more than `trailing_m` behind the last one |
| `u_turn` | the car turns round on the same road |
| `route_changed` | a route is set, cleared or recalculated; `meta.mode` follows |
| `graph_changed` | a different graph is loaded |

In route mode the main path follows the route even where another branch is more likely. The route branch's
`probability` is then the provider's `route_probability` (LB-043 documents the value), and the other branches
share what is left. Off-route sub-paths are still built, so the previews stay right if the driver leaves the
route. When the car leaves the route, the app reroutes and that is a `route_changed` reset.

## LB-043 provider

The provider is `Horizon` in the `LowbridgeHorizon` target of `engine/swift/LowbridgeEngine`. These are its
choices where the spec leaves room. Accuracy and per-fix cost are in `results/m5/LB-043.md`.

**Branch probabilities (free drive).** At a junction reached over edge `a`, each allowed branch `b` gets a score,
and the scores are normalised over the allowed branches. Banned branches score 0. The score is the product of
these factors:

| Factor | Value |
|---|---|
| road class of `b` | motorway 1.0, trunk 1.0, primary 0.8, secondary 0.6, tertiary 0.5, unclassified 0.35, residential 0.3, living_street 0.1, service 0.08, track 0.03, other 0.1 |
| absolute turn angle | up to 20 deg: 1.0; up to 45: 0.6; up to 120: 0.35; up to 160: 0.15; above: 0.05 |
| continuity: `b` has the same non-empty `name` as `a`, or shares a `ref` | x 3 |
| `a` is not a ramp and `b` is a ramp (`_link`) | x 0.5 |

An edge the path has already used scores 0, so a path never laps a loop or a roundabout. Probabilities are
rounded down to 0.001 and the continuation takes the remainder, so a junction still sums to 1 and the
continuation stays the largest. The continuation is the most probable allowed branch. Ties go to the lower
edge id. The weights are
`BranchWeights` and were picked on one set of simulated drives, then reported on another. LB-048 blends learned
counts into them (next section).

**Learned probabilities (LB-048).** The provider's optional `history` (`DrivingHistory`, LowbridgeHorizon) holds counts
of the junction choices this driver made. At a junction reached over edge `a`, the rule probabilities `r_i` above are
blended with the counts `n_i` of the branches taken there before:

`p_i = (k * r_i + n_i) / (k + N)`, over the allowed branches (`r_i > 0`); `N` is their total count.

- This is the mean of a Dirichlet prior built from the rules, worth **k = 2** pseudo-visits. The result sums to 1,
  banned, closed and already-used branches stay at 0, and with no counts the rules are used as they are (no
  rounding change, so every message is the same as without a history).
- **Why k = 2.** A branch the driver always takes overtakes the rules' favourite once `n > k * (r_favourite - r_taken)`.
  For a turn the rules give 0.10 against a favourite at 0.80, k = 2 needs two visits (0.55 against 0.40; after one
  visit it is 0.40 against 0.53). One visit is one observation: a detour or an errand should not turn the prediction.
  k = 1 learns from the first visit and scored the same from the second on the simulated drivers (`results/m5/LB-048.md`); larger k is slower to learn (k = 4
  needs 5 visits to reach 99%).
- **Cap.** The counts at one junction and approach total at most 30: past that they are scaled down together, so
  recent choices weigh more and a changed habit takes over. A branch never taken keeps at least `k * r / (k + 30)`
  of its rule share (6% of it for k = 2).
- **The blend is applied wherever probabilities are built**, before the continuation is chosen, before sub-paths are
  chosen by `min_probability`, and before route mode takes the route branch's `max(0.9, free probability)`. A path
  that is already built keeps its probabilities until it is rebuilt or the junction is refilled; the app hands the
  current history to the provider when it creates it.
- **Key** (survives a graph rebuild; edge and node ids do not): context `"<osm node id>/<incoming osm way id>/<arrival
  sector>"`, choice `"<outgoing osm way id>/<departure sector>"`. A sector is the edge's compass bearing at the node
  in 45 degree steps (0 north, 2 east, ...). Way ids alone do not tell a left from a right turn onto a through road
  (both edges carry the same way id) or the two directions along the approach, so the sector is the direction part
  of the key. A graph without `NODE_OSM_IDS` has no keys: rules only.
- **What is stored:** counts, and a counter that orders the contexts. No positions, times or trips. At most 50,000
  contexts are kept, the least recently updated first out. `Application Support/driving-history.json`, left out of
  backups, never uploaded; "Clear learned turns" in Settings deletes it.

**Known turns (voice).** `KnownRoads.turns` (app/Guidance) reads the same counts: a `turn`, `keep`, `fork`, `on_ramp` or
`off_ramp` maneuver whose junction was taken that way at least 5 times, and in at least 80 % of the visits from that side, is
"known". There the voice says the action alone ("Turn left"), once at the turn (on a road of 20 m/s or more, also half a mile
before), and no "Continue for …" preview. A turn chained to one that is not known keeps the full sentences. Road warnings, the
lane-to-get-out-of warning, coached driving levels and every turn the driver does not usually take are unchanged. History is
recorded on region graphs and on graphs joined from cells alike (the keys are OSM ids; `JunctionRecorder` starts over when
the graph changes).

**Usual roads (route planning).** The same counts give `options.usual`; see usual-ways.md.

**`route_probability` = 0.9.** In route mode the route branch gets `max(0.9, its free probability)`. The other
allowed branches share the rest in proportion to their free probabilities, or equally when those are all 0.
A route branch with no allowed alternative gets 1.0.

**Off-route sub-paths in route mode.** A sub-path is built when its free-drive path probability is at least
`min_probability`. That is the product of the free branch probabilities from the main path down, counting the
route branches as 1. The `probability` field still holds the route-mode value (for example 0.1 x 0.6 = 0.06).
Without this rule, a 0.9 route branch would leave almost no off-route previews. Sub-paths are never `on_route`.
A main path that reaches the route's last edge ends with `end: destination`. `route_offset_m` is set on the
main path when the car is on the route at a reset.

**Filling branches after a branch switch.** When `P` becomes the root, every path below it becomes more probable.
Some branches that had `path_id: null` (below `min_probability`, or beyond `max_depth`) now qualify. On the same
fix, after the `extend`, the provider sends `path` for each new sub-path and then an `update` with the junction's
branches, now carrying the new `path_id`. The store recomputes `probability` for every path below an `update`d
junction, and for the whole subtree when a trim makes the main path a root.

**Other choices.**
- The main path starts at the matched edge's source node; it does not reach back to an earlier node (as in
  the worked example).
- A branch switch is believed only when the sub-path's junction is within 250 m of the last position. A match
  on a sub-path further ahead is an `off_horizon` reset.
- `trim` cuts at edge boundaries: the new `start_m` is the start of the edge holding the point `trailing_m`
  behind the car. So up to one edge more than `trailing_m` is kept, and there is one `trim` per edge passed,
  not one per fix.
- A path ends `dead_end` where no allowed way forward is left (`region_edge` is not told apart yet).
- Turn restrictions are checked against the path's own edge history, so via-way bans hold. hgv-only bans apply
  with `hgv`. Vehicle closures (`Engine.vehicleClosures`) give `allowed: false`.
- Junction `control`, `approach_lanes`, `lane_indices` and the profiles other than `road` are LB-045's (next section).
- `match_confidence` is passed through from the matcher (LB-049 defines it).

## LB-045 profiles

Added by `Profiles.swift`, in the same pass that grows a path, so the main path, sub-paths, `extend` and the refill after a branch switch all
get them. Accuracy of the underlying attributes is in `results/m4/LB-039.md` and `results/m5/LB-044.md`; the per-fix cost is in `results/m5/LB-045.md`.

- **`speed_limit`.** One spot where the limit (or its conditions) changes; a stretch with a conditional rule always has its own spot, and so
  does the stretch after it. Conditions are evaluated at the fix time (graph timezone, 15 minute steps) for `Horizon.vehicle`. When a rule on
  the main path starts or ends as time passes, the provider sends the profile form of `update` for that stretch. Sub-paths are evaluated when built.
- **`lanes`, `lane_change`.** `count` comes from the edge's `lanes` tag. A change between consecutive edges is a `lane_change` spot at the
  start of the second edge, `added` for more lanes and `ends` for fewer, but only when both edges are the same way or have the same non-empty
  name (a turn onto a smaller road is not a lane ending). `side` is `null`: the graph keeps no `placement`, and OSM rarely says.
- **Junction `control`.** From FEATURES at the end of the approach edge, with route.md's direction rules (an untagged stop or give-way counts
  only on the minor approach): `traffic_signals` (also when the node has the signals flag), else `stop`, else `give_way`. `none` when the graph has
  FEATURES and nothing faces the approach; `null` on a graph before 1.2 with no signal flag.
- **`approach_lanes`, `lane_indices`.** LB-029's rules (route.md "Lane guidance"): the `turn:lanes` of the approach edge, used only if
  that way ends at the junction or within 30 m after it, and not when a value is unknown. `lane_indices` match a branch by its turn angle
  with route.md's modifier thresholds (under 20 degrees straight, 60 slight, 140 turn, 170 sharp), best tier first; a ramp that the approach is not,
  with no side, matches no lane. `starts_at_m` is where the tagged way starts on the path (at least `start_m`).
- **`curvature`.** One spot per shape point, in travel order, rounded to 1e-5. Shape points are the only places the graph stores curvature
  (graph.md `CURVATURE`); it is not zero at a node, only unknown, so spots are not added at nodes and the value holds between spots. An edge with
  no shape points gets one `0` spot at its middle, and a run of `0` spots is sent as its first and last. A graph without `CURVATURE` gives one `null` spot at the path start.
- **`gradient`.** One spot at the middle of every 50 m step of the graph's `GRADIENT`, `null` where a step is unknown. A graph without
  elevation gives one `null` spot at the path start.
- **`curve`.** A run of `curvature` samples of one sign, each with a radius of at most **300 m** (above that, LB-044's radii are about as
  large as the noise), no more than **60 m** apart, at least **20 m** long. `at_m` is its first sample, `length_m` reaches the last,
  `radius_m` is `1 / max |curvature_1pm|` at `apex_at_m`, and `advisory_mps = sqrt(2.0 x radius_m)`, a constant lateral acceleration of
  2.0 m/s2 (about 0.2 g): 50 m gives 10 m/s (22 mph), 100 m 14 m/s, 300 m 24 m/s. The provider does not compare it with the limit; that is the reader's job.
  A curve still open at the end of what has been grown is not sent: `curve.to_m` stays at its start until it closes in a later `extend` (or the
  path ends). A sub-path does not extend, so a curve open at its end is not sent.
- **`road_feature`.** FEATURES with route.md's direction rules. A feature at a junction node is at the offset of the node (the end of the approach edge).
- **`restriction`.** Every limit on the edge, for any vehicle; `blocks_vehicle` compares `Horizon.vehicle` (nil: `null`; `maxweight_hgv` is
  `false` for a vehicle that is not `hgv`). Consecutive edges with the same limit merge into one spot within one growth; a spot can be split where an `extend` started. Conditional vehicle limits are not read.

## Swift surface (for LB-043 / LB-045 / LB-047)

```swift
public enum HorizonMessage: Codable { case reset(Reset), meta(Meta), path(Path), extend(Extend), update(Update),
                                      position(Position), branchSwitch(BranchSwitch), trim(Trim) }
public protocol HorizonProvider { mutating func update(fix: MatchedFix) -> [HorizonMessage]; mutating func resync() -> [HorizonMessage] }
// LB-043: `Horizon(graph:config:weights:units:)` is the provider; `setRoute(_:)` sends the `route_changed` reset.
public struct HorizonStore {          // reconstructor; the only thing UI code reads
    public mutating func apply(_ m: HorizonMessage) throws   // throws on seq gap or unknown path id
    public var snapshot: HorizonSnapshot { get }
    public func value<T>(_ p: ProfileType<T>, aheadBy d_m: Double = 0) -> T?    // on the main path
    public func spots<T>(_ p: ProfileType<T>, within d_m: Double) -> [(distance_m: Double, value: T)]
    public func nextJunction(within d_m: Double) -> (distance_m: Double, junction: Junction)?
}
```

The names are indicative. The JSON above is the contract.

## LB-047 reader: the "ahead" feed

`AheadFeed` (`Ahead.swift`) is the reference reader for guidance, the speed-limit badge, the warning chip and a cluster: it applies the messages and
publishes the limit, the next features, restriction, curve and turn from the main path. It adds no fields to the horizon. The route reaches the
provider as `HorizonRoute(route)` from route.md 1.6 `edge_ids` / `start_offset_m`. See `results/m5/LB-047.md`.
LB-046 (free drive) adds three read-only fields to the reader's structs, so a place can be told once whatever the distance: `FeatureAhead.location`
(the feature spot's `location`), `RestrictionAhead.key` (`<type>@way<osm_way_id>`) and `CurveAhead.key` (`curve@way<osm_way_id>+<offset along that way in 10 m steps>`,
from the main path's edge at the curve's start). They come from the profiles already sent; the horizon messages do not change. See `results/m5/LB-046.md`.

## Relation to ADASIS v2

Based on the public ADASIS v2 protocol specification, v2.0.3 (December 2013), sections 3-5 [1]. The concepts
are described here in our own words.

| ADASIS v2 concept | What it is there | Here |
|---|---|---|
| Path index + offset (3.2, 3.4) | every position is a path id plus metres from the path start; 6-bit ids with 0-7 reserved, and 13-bit offsets of 1 m that wrap modulo 8191 | `path_id` (u32, never reused) + `offset_m` (float, no wrap) |
| Optimized path representation, main path, sub-paths (3.1) | the car's path is the main path; sub-paths branch off it at several levels; the provider sends as many levels as the clients need | the same, with `max_depth` and `min_probability` |
| POSITION message (4.4) | path, offset, speed, relative heading, position age, probability, current lane; optional alternative candidates | `position`; one candidate only; `lane_index` is `null` in v1 |
| STUB message (4.6, 5.2) | marks where a new path starts on its parent, with turn angle, relative probability (all stubs at a crossing, continuation included, sum to 100 %), road class, lanes, right of way, and a part-of-route flag | `junctions[].branches[]` with `turn_angle_deg`, conditional `probability`, `road_class`, `on_route`; right of way becomes junction `control` |
| Stub without path data (sub-path index 5) | a branch that exists but will get no path data | branch with `path_id: null` |
| Continuation stub (sub-path index 6) | carries turn angle and probability for the main path's own continuation | branch with `continuation: true` |
| SEGMENT message (4.5) | the most-used attributes (road class, form of way, speed limit, lanes) packed into one frame | the `road`, `speed_limit` and `lanes` step profiles |
| PROFILE SHORT / LONG (3.5, 4.7, 4.8) | a typed value along a path; the type fixes the interpolation (discrete step, linear, higher order, or attachment spot) | `profiles` with `kind` `step` / `linear` / `spot`; no higher-order or control points |
| Current length of transmitted path (3.4.3) | how far each message or profile type has been sent; it can differ by type | `to_m` per profile |
| META-DATA (4.9) | country, region, driving side, speed units, protocol and map versions, sent at a low rate | `meta`, with the graph's build stamp as the map version |
| Cyclic counter, retransmission flag (4.4-4.8) | a 2-bit counter per message type to spot losses, and a re-send marker | `seq` (u64) and `epoch`; no re-sends, since a resync is a `reset` |
| Update flag (5.6) | resends a stub, segment or profile at the same offset with new content | `update` |
| Implicit removal behind the trailing length (3.4.4, 5.4) | the client deletes data behind the car, and sub-paths whose stub has been passed | explicit `trim` |
| Re-initialise: a stub with invalid path and offset (5.4) | v2 has no reset message type; this special stub clears the client | explicit `reset` with a `reason` |
| Backward jump, U-turn (5.5) | the provider deletes the path and starts a new one that is not linked by a stub | `reset` with `jump_back` / `u_turn` |

**Not adopted:** CAN framing and multiplexing, bit-packed fields, and the 8 km offset range; system-specific
messages; ADASIS v2 Mini (a segment-only mode); Bézier and other control-point profiles; multiple position
candidates. ADASIS v3 (lane-level, over Ethernet) is out of scope.

Commercial phone SDKs use the same model: a path id plus an offset, and sub-paths that start at an offset on
their parent [2][3].

## Worked example: North Duke Street at Stadium Drive, Durham

The junction is graph node `1269947` (OSM node `170587535`, `highway=traffic_signals`) in
`data/lb044/north-carolina.graph`: graph v1.3, `built_at` 2026-12-15T04:50:06Z, OSM 2026-12-13T21:20:59Z. LB-029
used this junction as case 2. The car is northbound on North Duke Street (US 501), 150 m short of the signal.

The example is the provider's own output on that graph, with the position and time below, `ahead_m` 250,
`sub_path_m` 60, `min_probability` 0.05 and `max_depth` 1 (the tests compare the JSON here with the provider's snapshot, so the two cannot
drift apart). From the graph:

- **The approach** is edge `2935319` (way 42288490), 245.2 m from node `1269922`. It is trunk, 56 km/h tagged
  (35 mph), with 2 lanes, `turn:lanes` `through|through;right`, and a final bearing of 355.1.
- **The branches** are:
  - North Duke Street ahead, edge `2935378` (way 1388719379, bearing 356.0, 64 km/h tagged = 40 mph);
  - Stadium Drive right (east), edge `2935379` (way 1491677023, bearing 96.6, tertiary);
  - Stadium Drive left (west), edge `2935377` (way 682840198, bearing 277.4).
- **The turn angles** are therefore +1, +102 and -78.
- **The probabilities** are LB-043's: 0.896 ahead and 0.052 for each side road, so both side roads reach `min_probability` and get a sub-path
  (path 2 is the left turn, which was found first, and path 3 the right turn).

The example is a snapshot, built by the messages `reset`, `meta`, `path` (1, 2, 3) and `position`:

```json
{
  "epoch": 1,
  "horizon_version": "1.1",
  "meta": {
    "config": {"ahead_m": 250, "max_depth": 1, "min_probability": 0.05, "sub_path_m": 60, "trailing_m": 100},
    "country": "US",
    "driving_side": "right",
    "graph": {"built_at": "2026-12-15T04:50:06Z", "osm_timestamp": "2026-12-13T21:20:59Z", "region": "north-carolina"},
    "mode": "free",
    "units": "imperial"
  },
  "paths": [
    {
      "edges": [
        {"edge": 2935319, "length_m": 245.2, "osm_way_id": 42288490, "start_m": 0},
        {"edge": 2935378, "length_m": 95.1, "osm_way_id": 1388719379, "start_m": 245.2},
        {"edge": 2935387, "length_m": 7.7, "osm_way_id": 257636252, "start_m": 340.3}
      ],
      "end": "open",
      "end_m": 348,
      "id": 1,
      "junctions": [
        {
          "approach_lanes": {"lanes": [["through"], ["through", "right"]], "starts_at_m": 0},
          "branches": [
            {
              "allowed": true,
              "continuation": false,
              "edge": 2935377,
              "on_route": false,
              "osm_way_id": 682840198,
              "path_id": 2,
              "probability": 0.052,
              "road": "Stadium Drive",
              "road_class": "tertiary",
              "turn_angle_deg": -78
            },
            {
              "allowed": true,
              "continuation": true,
              "edge": 2935378,
              "lane_indices": [0, 1],
              "on_route": false,
              "osm_way_id": 1388719379,
              "path_id": 1,
              "probability": 0.896,
              "road": "North Duke Street",
              "road_class": "trunk",
              "turn_angle_deg": 1
            },
            {
              "allowed": true,
              "continuation": false,
              "edge": 2935379,
              "lane_indices": [1],
              "on_route": false,
              "osm_way_id": 1491677023,
              "path_id": 3,
              "probability": 0.052,
              "road": "Stadium Drive",
              "road_class": "tertiary",
              "turn_angle_deg": 102
            }
          ],
          "control": "traffic_signals",
          "node": 1269947,
          "offset_m": 245.2,
          "osm_node_id": 170587535
        }
      ],
      "on_route": false,
      "probability": 1,
      "profiles": {
        "curvature": {"kind": "linear", "spots": [{"at_m": 84.5, "curvature_1pm": 0}, {"at_m": 344.1, "curvature_1pm": 0}], "to_m": 348},
        "curve": {"kind": "spot", "spots": [], "to_m": 348},
        "gradient": {
          "kind": "linear",
          "spots": [
            {"at_m": 25, "gradient_pct": -5.5},
            {"at_m": 75, "gradient_pct": -3},
            {"at_m": 125, "gradient_pct": 0},
            {"at_m": 175, "gradient_pct": 2.5},
            {"at_m": 222.6, "gradient_pct": 3},
            {"at_m": 270.2, "gradient_pct": 3},
            {"at_m": 317.7, "gradient_pct": 3},
            {"at_m": 344.1, "gradient_pct": -1}
          ],
          "to_m": 348
        },
        "lane_change": {"kind": "spot", "spots": [], "to_m": 348},
        "lanes": {"kind": "step", "spots": [{"at_m": 0, "count": 2}], "to_m": 348},
        "restriction": {"kind": "spot", "spots": [], "to_m": 348},
        "road": {
          "kind": "step",
          "spots": [
            {
              "at_m": 0,
              "bridge": false,
              "link": false,
              "name": "North Duke Street",
              "ref": "US 501",
              "road": "North Duke Street",
              "road_class": "trunk",
              "roundabout": false,
              "toll": false,
              "tunnel": false
            }
          ],
          "to_m": 348
        },
        "road_feature": {
          "kind": "spot",
          "spots": [
            {
              "applies_to": "all",
              "at_m": 245.2,
              "detail": "",
              "length_m": 0,
              "location": {"lat": 36.033466, "lon": -78.905636},
              "osm_way_id": 42288490,
              "type": "traffic_signals"
            }
          ],
          "to_m": 348
        },
        "speed_limit": {
          "kind": "step",
          "spots": [
            {"at_m": 0, "conditions": [], "limit_mps": 15.6, "source": "maxspeed", "unit": "mph", "value": 35},
            {"at_m": 245.2, "conditions": [], "limit_mps": 17.9, "source": "maxspeed", "unit": "mph", "value": 40}
          ],
          "to_m": 348
        }
      },
      "start_m": 0
    },
    {
      "edges": [{"edge": 2935377, "length_m": 69.6, "osm_way_id": 682840198, "start_m": 0}],
      "end": "open",
      "end_m": 69.6,
      "id": 2,
      "junctions": [],
      "on_route": false,
      "parent_id": 1,
      "parent_offset_m": 245.2,
      "probability": 0.052,
      "profiles": {
        "curvature": {
          "kind": "linear",
          "spots": [
            {"at_m": 15.3, "curvature_1pm": 0.00416},
            {"at_m": 26.1, "curvature_1pm": 0.00416},
            {"at_m": 37.9, "curvature_1pm": 0.00401},
            {"at_m": 58.5, "curvature_1pm": 0.00387}
          ],
          "to_m": 69.6
        },
        "curve": {"kind": "spot", "spots": [], "to_m": 15.3},
        "gradient": {"kind": "linear", "spots": [{"at_m": 25, "gradient_pct": -2.5}, {"at_m": 59.8, "gradient_pct": -1}], "to_m": 69.6},
        "lane_change": {"kind": "spot", "spots": [], "to_m": 69.6},
        "lanes": {"kind": "step", "spots": [{"at_m": 0, "count": 1}], "to_m": 69.6},
        "restriction": {"kind": "spot", "spots": [], "to_m": 69.6},
        "road": {
          "kind": "step",
          "spots": [
            {
              "at_m": 0,
              "bridge": false,
              "link": false,
              "name": "Stadium Drive",
              "ref": "",
              "road": "Stadium Drive",
              "road_class": "tertiary",
              "roundabout": false,
              "toll": false,
              "tunnel": false
            }
          ],
          "to_m": 69.6
        },
        "road_feature": {"kind": "spot", "spots": [], "to_m": 69.6},
        "speed_limit": {"kind": "step", "spots": [{"at_m": 0, "conditions": [], "limit_mps": 15.6, "source": "maxspeed", "unit": "mph", "value": 35}], "to_m": 69.6}
      },
      "start_m": 0
    },
    {
      "edges": [{"edge": 2935379, "length_m": 126.9, "osm_way_id": 1491677023, "start_m": 0}],
      "end": "open",
      "end_m": 126.9,
      "id": 3,
      "junctions": [],
      "on_route": false,
      "parent_id": 1,
      "parent_offset_m": 245.2,
      "probability": 0.052,
      "profiles": {
        "curvature": {
          "kind": "linear",
          "spots": [
            {"at_m": 13.6, "curvature_1pm": -0.00299},
            {"at_m": 14.6, "curvature_1pm": -0.00289},
            {"at_m": 56.2, "curvature_1pm": 0.00173},
            {"at_m": 79.4, "curvature_1pm": 0},
            {"at_m": 119.6, "curvature_1pm": 0}
          ],
          "to_m": 126.9
        },
        "curve": {"kind": "spot", "spots": [], "to_m": 126.9},
        "gradient": {
          "kind": "linear",
          "spots": [{"at_m": 25, "gradient_pct": 3.5}, {"at_m": 75, "gradient_pct": 3}, {"at_m": 113.4, "gradient_pct": 2.5}],
          "to_m": 126.9
        },
        "lane_change": {"kind": "spot", "spots": [], "to_m": 126.9},
        "lanes": {"kind": "step", "spots": [{"at_m": 0, "count": 1}], "to_m": 126.9},
        "restriction": {"kind": "spot", "spots": [], "to_m": 126.9},
        "road": {
          "kind": "step",
          "spots": [
            {
              "at_m": 0,
              "bridge": false,
              "link": false,
              "name": "Stadium Drive",
              "ref": "",
              "road": "Stadium Drive",
              "road_class": "tertiary",
              "roundabout": false,
              "toll": false,
              "tunnel": false
            }
          ],
          "to_m": 126.9
        },
        "road_feature": {"kind": "spot", "spots": [], "to_m": 126.9},
        "speed_limit": {"kind": "step", "spots": [{"at_m": 0, "conditions": [], "limit_mps": 15.6, "source": "maxspeed", "unit": "mph", "value": 35}], "to_m": 126.9}
      },
      "start_m": 0
    }
  ],
  "position": {
    "accuracy_m": 5,
    "edge": 2935319,
    "edge_offset_m": 95.2,
    "heading_deg": 357,
    "lat": 36.03212,
    "lon": -78.905532,
    "match_confidence": 0.97,
    "offset_m": 95.2,
    "path_id": 1,
    "speed_mps": 15.2,
    "time": "2026-12-15T13:06:40Z"
  },
  "seq": 6
}
```

How to read it:

- **The main path ahead.** The signal is 150.0 m ahead (`245.2 - 95.2`). The limit rises from 35 to 40 mph
  there. Both lanes continue straight ahead, and only lane 1 (the right lane, 0-based) turns right. The signal is in `road_feature` and in the
  junction's `control`.
- **The profiles.** The road is nearly straight, so path 1's `curvature` is two `0` spots; its `gradient` has one spot per 50 m step (the last
  step is short), and its `curve` is empty. Path 2 (Stadium Drive, left) bends right at a radius of 240 to 260 m, and it ends inside that
  bend: its `curve.to_m` is 15.3, the start of the open curve, and a later `extend` would complete it. Path 3's `curve.to_m` is its `end_m`.
- **The ends.** Path 1 ends at the first node at or beyond `95.2 + 250 = 345.2` (node 1269951, at 348.0). A sub-path ends at the first node beyond 60 m.
- **Probabilities.** The branches at each junction sum to 1, and each sub-path's `probability` is 1.0 x its branch.

**The car then turns right.** The next fix puts it 12 m into Stadium Drive, and the provider sends:

```json
{"horizon_version": "1.1", "epoch": 1, "seq": 6, "type": "branch_switch", "from_path_id": 1, "to_path_id": 3, "junction_offset_m": 245.2, "reason": "turned"}
{"horizon_version": "1.1", "epoch": 1, "seq": 7, "type": "position", "path_id": 3, "offset_m": 12.0, "edge": 2935379, "edge_offset_m": 12.0, "lat": 36.033454, "lon": -78.905503, "heading_deg": 94, "speed_mps": 7.5, "accuracy_m": 5.0, "match_confidence": 0.95, "lane_index": null, "time": "2026-12-15T13:06:53Z"}
{"horizon_version": "1.1", "epoch": 1, "seq": 8, "type": "trim", "cuts": [], "removed": [1]}
```

After these come `extend` messages that grow path 3 to `12.0 + 250` m, and `path` messages for its new
sub-paths (not shown). Path 3 is now the main path, with `parent_id` set to `null` and `probability` 1.0. It
was not rebuilt, and its profiles keep what was sent.

## Open questions

1. **LB-039 shapes.** Resolved by LB-045 (v1.1): the horizon follows route.md's `speed_limits` and `road_features` names (see "Profiles").
2. **Curve warnings.** Resolved by LB-045: a derived `curve` spot (start, length, apex radius, advisory speed) is a provider-side profile, so LB-046
   and LB-047 do not each compute it from `curvature`. The thresholds are in "LB-045 profiles". Whether 2.0 m/s2 is the right comfort level for a
   warning is for LB-047 to tune; the constant is `Horizon.curveLateralAccel_mps2`.
3. **Lane endings.** `lane_change.side` is `null`: the graph has no lane placement and OSM rarely gives it. A graph field for `placement` would
   fill it later.
4. **Route probability.** Resolved by LB-043: see "LB-043 provider".
5. **Multiple position candidates** (ADASIS position index) are left out until map matching v2 (M6) produces
   them.
6. **Profile `update`.** The provider uses it for `speed_limit` only (conditional limits). Other profiles never change after they are sent.

## Sources

1. ADASIS Forum, *ADASIS v2 Protocol*, v2.0.3, December 2013, sections 3.1-3.5, 4.4-4.9 and 5.2-5.6:
   <https://adasis.org/wp-content/uploads/sites/10/2024/08/200v2.0.3-D2.2-ADASIS_v2_Specification.0.pdf>
   (v2.0.1 mirror: <https://hvcs.ornl.gov/resources/docs/200v2.0.1-D2.2-ADASIS-v2-Specification.0.pdf>)
2. TomTom Navigation SDK for iOS, `HorizonPath`:
   <https://developer.tomtom.com/assets/downloads/tomtom-sdks/ios/api-reference/0.44.2/Structs/HorizonPath.html>
3. HERE SDK, `ElectronicHorizonPosition`:
   <https://docs.here.com/here-sdk/page/sdk-for-android-explore-api-reference-latestelectronichorizonposition>
4. Gap analysis (background, M5 scope): <https://claude.ai/artifact/3mmcazKsEfPuCedPZAp5mf>
