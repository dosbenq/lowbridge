# Route request / response

**Status: v1.20** (1.20 adds `options.usual` and `route.usual`, [usual-ways.md](usual-ways.md); 1.19 adds `options.arrive_curb_side` and `route.curb`, [curb-side.md](curb-side.md); 1.18 adds `options.no_hard_lefts`, `route.lefts` and `route.unlit_lefts`, [hard-lefts.md](hard-lefts.md); 1.17 adds `maneuver.lane_advice`, `maneuver.lane_after` and `route.lane_traps`, and narrows `lanes[].preferred` by the next turn even where it has no lane data, "Lane cues"; 1.16 adds `options.calm`, `route.hard_turns`, `route.tradeoff` and `maneuver.hard`, ND-5 and ND-6, [calm.md](calm.md); 1.15 makes travel times depend on road class, place and the hour of `departure_time`, NAV-3, [costs.md](costs.md); no field changes; 1.14 opens destination-only roads around a closed-in end, and adds `location` to `error.blocking`, NAV-18; 1.13 adds `route.tolls`, NAV-12; 1.12 adds the `traffic` request overlay, LB-199; 1.11 makes `options.intersection_costs` default `true`, LB-198; 1.10 adds `options.lane_corridors` and `route.lane_corridors`, LB-066; 1.9 adds `options.intersection_costs` and `meta.intersection_costs`, LB-197; 1.8 adds `route.lane_moments` and lookahead `preferred` lanes, LB-067; 1.1 adds `destination_ref`, `road` and `distance_before_m` to maneuvers, LB-026; 1.2 adds
`route.speed_limits` and `route.road_features`, LB-039; 1.3 adds `options.avoid_highways` and the avoid warnings, LB-052; 1.4 adds `waypoints`, `route.legs` and the `arrive_waypoint` maneuver, LB-051; 1.5 adds `options.alternatives` and `routes`, LB-050; 1.6 adds `route.edge_ids` and `route.start_offset_m`, LB-047; 1.7 adds `waypoints[i].number` and the `waypoint_index`, `waypoint_number`, `waypoint_label` response fields, #121). Contract between the route engine (Swift, `LowbridgeEngine`) and its callers:
the iPhone and CarPlay app, the command-line tool and tests. The Swift API mirrors this JSON
one-to-one (`Codable` structs); JSON is the canonical form for tests, fixtures and the CLI.

Changes: additive fields bump the minor version (`1.x`) and callers ignore unknown fields.
Renaming or removing a field, or changing a unit, needs `2.0`.

## Conventions

- Coordinates are objects `{"lat": .., "lon": ..}` in WGS84 degrees, except `geometry`, which
  is a GeoJSON `LineString` (`[lon, lat]` pairs, 6 decimals) so MapLibre can draw it directly.
- Units are SI and named in the field: `_m` metres, `_s` seconds, `_kg` kilograms,
  `_deg` degrees clockwise from north (0-359). Display conversion to feet, miles and mph is the
  app's job, using `options.units`.
- Optional fields may be omitted or `null`; both mean "not set".

## Request

| Field | Type | Req. | Notes |
|---|---|---|---|
| `origin` | coordinate | yes | snapped to the nearest routable edge |
| `start_heading_deg` | number | no | direction of travel at the origin, degrees clockwise from true north, 0-360 (else `invalid_request`). For rerouting after a missed turn: a starting edge whose direction at the snapped point is more than 90 degrees off the heading gets a 6 hour penalty, so the route continues forward and turns round later; it U-turns at the start only when nothing else reaches the destination. The penalty is not part of `duration_s`. Omitted: no preference. `origin.heading_deg` is accepted as an alias (`start_heading_deg` wins). |
| `destination` | coordinate | yes | |
| `departure_time` | string | no | ISO 8601 with offset, e.g. `2026-12-15T07:30:00-05:00`. Default: now for restrictions, and a weekday midday for travel times (1.15: send the time to get the speeds of that hour). Conditional restrictions are evaluated at this time for the whole route (v1); with `waypoints`, each later leg uses this time plus the durations of the legs before it. |
| `vehicle` | object | no | omitted: an ordinary car, no size limits checked |
| `vehicle.height_m` | number | no | |
| `vehicle.width_m` | number | no | |
| `vehicle.length_m` | number | no | |
| `vehicle.weight_kg` | number | no | gross weight |
| `vehicle.axle_load_kg` | number | no | |
| `vehicle.axles` | int | no | axle count, for `axles>N` conditions on weight limits and bans. Omitted: for an `hgv` the condition is assumed to hold (`unverified_limits`), otherwise it is not checked. |
| `vehicle.hgv` | bool | no | heavy goods vehicle; default `false`. Turns on `hgv=*`, `maxweight:hgv` and truck-only turn restrictions. |
| `vehicle.articulated` | bool | no | default `false` |
| `vehicle.hazmat` | bool | no | default `false` |
| `waypoints` | list of coordinate | no | stops between `origin` and `destination`, driven in the given order (LB-051; at most 20, else `invalid_request`). Each is routed as its own leg with the same `vehicle` and `options` (including the `avoid_*` ones). **Leg n departs at `departure_time` + the `duration_s` of legs 1 to n-1** (no `departure_time`: the time the request is handled, read once), so time-conditional restrictions, conditional speed limits and the learned time band on a later leg are evaluated at its own departure time, not at the trip's start. The departure is not rounded; only the 15-minute week-mask cells and the hour bands are coarse. Under `"learned"` the per-trip constant is added once per trip, to leg 1's `duration_s` (so the legs still sum to `route.duration_s`), and leg 2 then departs after it too. The band, and so the constant, is that of the trip's departure; `start_heading_deg` applies to the first leg only. Each may carry a `name` (its label, spoken in the arrival instruction and echoed as `waypoint_label`) and a `number` (optional int >= 1, else `invalid_request`; the stop's number in the whole trip, default its 1-based position in `waypoints`). A caller that reroutes after some stops were reached sends only the remaining ones, each with its original `number`, so the engine numbers them as the trip does and no caller has to rewrite the instruction text (#121). Both are additive. A leg that fails returns its error with `leg N: ` in front of the message. Omitted or empty: a plain route. |
| `options.avoid_tolls` | bool | no | default `false`. Edges with `toll=yes` (graph flag bit 3). See "Avoid options". |
| `options.avoid_highways` | bool | no | default `false`. Motorways and their links (`road_class` 0); trunk and primary roads are not highways here. (1.3) |
| `options.avoid_ferries` | bool | no | default `false`. Car ferries (graph flag bit 4, built from LB-052 on). |
| `options.cost_model` | string | no | `"base"` (default; `"speed_limit"` is an accepted alias): edge time from the graph `weight_ms`. `"learned"`: edge time from the learned speed factors, chosen by `departure_time` (see [speeds.md](speeds.md)); if the engine has no valid speeds file it falls back to `"base"`, sets `meta.cost_model` to `"base"` and adds a `cost_model_fallback` warning. `"traffic"` is reserved and returns `unsupported_option`. |
| `options.intersection_costs` | bool | no | (1.9) default `true` (1.11; `false` in 1.9 and 1.10; `false` now gives the speed-limit search without turn costs, for tests and comparisons): turn and intersection costs ([costs.md](costs.md)): time lost at turns (by angle and side of the road; U-turns costly, and not allowed in the middle of a road), at traffic signals, stop and give-way signs on the route's approach, and on town streets. They count in the search and in every `duration_s`. Combines with `cost_model` (under `"learned"` the learned weights stay on top, see costs.md), `avoid_*`, `vehicle`, `waypoints` and `alternatives`. |
| `options.alternatives` | int | no | (1.5) 0-3 (else `invalid_request`), default 0; ignored when `waypoints` are given: how many alternative routes to look for besides the best one; see "Alternatives". 0 or omitted: the response has no `routes` and is otherwise unchanged. |
| `options.calm` | bool | no | (1.16) default `false`: the calmer route for a Beginner (ND-6, [calm.md](calm.md)): fewer left turns across traffic, highway merges and large intersections, if one exists that takes at most `min(20%, 8 min)` longer than the fastest. `routes[0]` is then the route to take and `route` is the same; `routes[1]` is the fastest, when the calm route is not it. Ignored (and `options.alternatives` with it) with `waypoints`, with `vehicle.hgv`, and with `intersection_costs: false`. |
| `options.no_hard_lefts` | bool | no | (1.18) default `false`: any driver, fewer left turns onto or across big roads where the map shows no light ([hard-lefts.md](hard-lefts.md)). When it changes the route, `routes[0]` is the route to take and `routes[1]` the fastest. Ignored with `vehicle.hgv` and `intersection_costs: false`. |
| `options.arrive_curb_side` | bool | no | (1.19) default `false` (the app always sends `true`): beside a wide two-way road, arrive with the destination on the driver's side of it when that costs little ([curb-side.md](curb-side.md)). Ignored with `vehicle.hgv` and `intersection_costs: false`. |
| `options.usual` | object | no | (1.20) junction context -> the choice the driver usually makes there. A usual way at most a few minutes slower goes first, the fastest after it ([usual-ways.md](usual-ways.md)). Ignored with `calm`, `no_hard_lefts`, `vehicle.hgv`, `intersection_costs: false` and ends over 100 km apart. |
| `options.lane_corridors` | bool | no | (1.10) default `false`: also return `route.lane_corridors` (lane geometry near lane moments, see "Lane corridors"), on `route` and on every entry of `routes`. Off, the response is unchanged. |
| `options.units` | string | no | `"imperial"` (default) or `"metric"`: units in `instruction` text only |
| `options.language` | string | no | BCP 47; v1 supports `"en-US"` only |

A road whose limit is below the vehicle's value is closed to it.

**Missing dimensions.** When `vehicle.hgv` is true and `height_m`, `width_m`, `length_m` or `weight_kg` is omitted, the engine does not guess: it **avoids by default** every road whose limit depends on a missing dimension (a posted `maxheight`, `maxwidth`, `maxlength`, `maxweight`, `maxweight:hgv`, or a conditional rule whose vehicle condition uses it; the condition is assumed to hold). Each such road the unrestricted route would have used gets an `unverified_limits` warning naming the road and the missing field, and if no legal route remains the result is `no_legal_route` (`vehicle_value` null). There is no opt-out: the way to lift it is to send the dimension. Requests that are not hgv are unchanged (an omitted dimension is not checked). `axle_load_kg` is not covered here.

**The app's vehicle profile must require `height_m` and `weight_kg` (and should collect `width_m` and `length_m`) whenever `hgv` is set.** Destination-only roads
(`access` bit 2, and bit 1 when `vehicle.hgv` is true, in [graph.md](graph.md)) may be used only at the start or end of a route: the first segment is the set of destination-only roads connected to the origin's road, the last one those connected to the destination's. A route may not use any other destination-only road, with one exception (1.13): when no route exists under that rule and an end lies on ordinary roads that can only be left (or entered) over destination-only roads, those roads open for this trip, and the route carries a `destination_only` warning naming the road. "Closed in" means the area around the end holds at most 80 km of road (each direction counted; `VehicleFilter.endAreaKm`), so a destination-only link between two large parts of the network stays closed. On a graph joined from cells, an area that reaches roads which are not loaded never counts as closed in. A road closed for another reason (a vehicle limit, a time rule) never opens. If the only routes need any other destination-only road, the error is `no_legal_route`.

## Avoid options (1.3, LB-052)

A preference, not a ban. In the search an avoided edge costs 10 times its time plus 60 s (capped at 50,000 s), so the route detours when a detour that is not absurdly longer exists, and uses the edge when nothing else reaches the destination. The penalty is never part of `duration_s`, `distance_m` or a maneuver time. Each avoided kind the route still uses gets one warning per road name, `toll_not_avoided`, `highway_not_avoided` or `ferry_not_avoided`, message `Could not avoid the toll road NC 540`, with `location` and `osm_way_id` of its first edge. Origin and destination may snap onto an avoided road. The options combine with `cost_model`, `vehicle` and `start_heading_deg`. A graph built before LB-052 has no ferry edges (nothing to avoid); toll data was always there. Where a toll cannot be avoided the per-edge penalty can reward leaving a toll bridge and coming back on, so when the avoiding route still pays at least half the tolled distance of the ordinary one, the ordinary route is returned, with `toll_not_avoided` warnings.

**Ferry time (LB-101).** A car ferry edge's time is the crossing (the OSM `duration` tag when present, else 12 km/h) plus a fixed 20 min boarding wait, once per boarding, built into `weight_ms` (graph.md). So it counts in the search and in `duration_s` and the ferry maneuver's time; a driver is routed onto a ferry only when it beats the road even with the wait. A graph built before LB-101 has ferries without the wait.

## Response

| Field | Type | Notes |
|---|---|---|
| `status` | string | `"ok"` or `"error"` |
| `route` | object | present when `status` is `"ok"` |
| `route.distance_m` | number | |
| `route.duration_s` | number | sum of edge times under `cost_model`, plus turn costs; under `"learned"` it also includes the per-trip constant, which is not in any maneuver's `duration_s` |
| `route.geometry` | GeoJSON LineString | from snapped origin to snapped destination |
| `route.snapped_origin`, `route.snapped_destination` | coordinate | points on the road actually used |
| `route.maneuvers` | list of maneuver | in order; first is `depart`, last is `arrive` |
| `route.legs` | list of leg | only with `waypoints` (LB-051): one per leg, `{distance_m, duration_s, arrive_maneuver_index}` (plus `waypoint_index`, `waypoint_number`, `waypoint_label` on every leg but the last, as on its `arrive_waypoint` maneuver, #121), where the index is the `arrive_waypoint` (or last `arrive`) maneuver ending the leg. `distance_m`, `duration_s`, `geometry`, `speed_limits` and `road_features` cover the whole trip. |
| `route.warnings` | list of warning | may be empty |
| `route.speed_limits` | list of speed limit | (1.2) posted limits along the route, see "Speed limits"; empty on graphs before 1.2 that have no tagged `maxspeed` |
| `route.edge_ids` | list of int | (1.6) graph edge ids the route drives over, in order, one per edge (graph.md `EDGES`). Present on every route the engine returns; omitted by older engines, and the list holds a repeated edge if the route does. It lets the horizon (`horizon.md`) follow the route as its main path: `HorizonRoute(edges: edge_ids, start_offset_m: start_offset_m)`. With `waypoints` the legs' lists are joined (the edge a leg ends on is not repeated by the next). Ids are only valid for the graph build named in `meta.graph`. |
| `route.start_offset_m` | number | (1.6) metres from the start of `edge_ids[0]` to `snapped_origin`, 0.01 m; present with `edge_ids`. Route distance 0 (`speed_limits.from_m`, `road_features.distance_m`) is at this offset on the first edge. |
| `route.lane_moments` | list of lane moment | (1.8) where to be in which lane before freeway exits and forks, in route order; see "Lane moments". `[]` when no maneuver has lane data. |
| `route.lane_corridors` | list of lane corridor | (1.10) only with `options.lane_corridors`: one per maneuver with lane data, in route order (exits and forks, also `count_only`, and turns with turn:lanes, so more than `lane_moments`; join the two on `maneuver_index`); see "Lane corridors". May be empty. |
| `route.hard_turns` | list of hard turn | (1.16) the turns on this route that are hard for a new driver, in route order: `{kinds, geometry_index, location, maneuver_index}`. `kinds` is a list from `left_across_traffic`, `merge`, `large_intersection` (definitions in [calm.md](calm.md)); `maneuver_index` is the maneuver the turn belongs to, `null` when it has none (a ramp that joins a motorway with no instruction of its own). `[]`: none. Absent when the route was made without turn costs. Also on every entry of `routes`, and joined over the legs with `waypoints`. |
| `route.tradeoff` | object | (1.16) only with `options.calm`, on `route` and `routes[0]`: `{chosen, reason, extra_s, cap_s, fastest_duration_s, fastest, route, fewer, strength, summary}`. `chosen` is `calm` or `fastest`; for `fastest`, `reason` is `already_calm`, `no_calmer_route`, `over_cap` or `too_long` (the fastest route takes over 72 hours) or `low_memory` (a long trip on a phone with too little memory free); no calm search is made in the last two. `extra_s` is the chosen route's time over the fastest (0 for `fastest`), `cap_s` the most a calm route may take over it. `fastest`, `route` and `fewer` are counts `{left_across_traffic, merge, large_intersection}` on the fastest route, on the chosen one, and the difference. `summary` is one plain sentence for the route card, for example "2 min longer, 3 fewer left turns across traffic". |
| `route.lefts` | object | (1.18) only with `options.no_hard_lefts`, on `route` and `routes[0]`: `{chosen, reason, extra_s, added_s, cap_s, before, after}` ([hard-lefts.md](hard-lefts.md)). |
| `route.unlit_lefts` | list | (1.18) only with `options.no_hard_lefts`, on every route: the hard lefts it keeps, `{geometry_index, location, maneuver_index, road, from_road, u_turn}`. |
| `route.curb` | object | (1.19) only when `options.arrive_curb_side` changed the end of the route: `{extra_s}`, the seconds that takes over arriving from the other direction. |
| `route.usual` | object | (1.20) only with `options.usual`, on `route` and `routes[0]` when that is the usual way and not the fastest: `{extra_s, cap_s, fastest_duration_s}`. |
| `route.tolls` | object | (1.13) the toll stretches of the route: `{has_toll, length_m, segments}`; each segment `{name, ref, kind, from_m, length_m, location, end_location, osm_way_id}`. `kind` is `road`, or `bridge` / `tunnel` when most of the stretch is one (a flat-fee crossing). `segments` is `[]` for a toll-free route; the field is absent only on engines before 1.13, so a caller must not say "no tolls" then. Built from graph flag bit 3 (OSM `toll=yes` only: not `toll:motorcar`, not HOT or express lanes without `toll=yes`). Toll edges with under 400 m of other road between them are one segment, named after the named road with most toll length. No prices: the graph has none; the app estimates a range per state (trip_cost.md). Also on every entry of `routes` and, with `waypoints`, joined over the legs. |
| `route.road_features` | list of road feature | (1.2) signs, signals, hazards and vehicle limits ahead, in order of `distance_m`; see "Road features" |
| `routes` | list of route | (1.5) only when `options.alternatives` > 0 and `status` is `"ok"`: the best route first (the same as `route`), then up to `options.alternatives` alternatives, fastest first; may hold just the best route |
| `error` | object | present when `status` is `"error"`, see "Errors" |
| `meta.engine_version` | string | |
| `meta.graph` | object | `region`, `osm_timestamp`, `built_at` from the graph `METADATA` |
| `meta.cost_model` | string | the model actually used: `"base"` or `"learned"` |
| `meta.intersection_costs` | bool | (1.9) `true` when turn and intersection costs were applied (the default since 1.11); omitted when the request turned them off |
| `meta.compute_ms` | number | engine time, excluding JSON encoding |

### Maneuver

| Field | Type | Notes |
|---|---|---|
| `type` | string | `depart`, `arrive`, `arrive_waypoint` (the end of a leg before the last, with `instruction` "Stop <number> ahead: <name>" (on arrival the app says "You have arrived at stop <number>, <name>") and the structured fields below; the next leg then starts with a `depart` at the same `geometry_index`), `turn`, `continue` (road changes name, no turn), `merge`, `on_ramp`, `off_ramp`, `fork` (split of a ramp), `keep` (split of a road), `roundabout`, `u_turn`. Continuing on the same road (same name, a shared `ref`, or both unnamed) gives no maneuver. |
| `waypoint_index`, `waypoint_number`, `waypoint_label` | int, int, string | only on `arrive_waypoint` (#121; absent elsewhere): the stop's 0-based position in the request's `waypoints`, its trip number (the request's `number`, default index + 1) and its `name` (null when unnamed). Callers should show and speak from these, not parse `instruction`, which is English only. |
| `modifier` | string | `sharp_left`, `left`, `slight_left`, `straight`, `slight_right`, `right`, `sharp_right`, `uturn`; `null` for `depart` / `arrive` |
| `location` | coordinate | where the maneuver happens |
| `geometry_index` | int | index into `route.geometry` coordinates of `location` |
| `bearing_before_deg`, `bearing_after_deg` | number | |
| `distance_m` | number | from this maneuver to the next one |
| `distance_before_m` | number | (1.1) from the previous maneuver to this one, i.e. the previous `distance_m`; `0` for `depart`. "In 0.4 mi, take exit 279B" |
| `duration_s` | number | from this maneuver to the next one |
| `street_name` | string | name of the road taken after the maneuver; `""` if unnamed |
| `ref` | string | route number after the maneuver, e.g. `"I 40"`; `""` if none |
| `destination` | string | signpost text: `destination` tag, else `destination:street` (1.1); `;`-separated as tagged; `""` if none |
| `destination_ref` | string | (1.1) signposted route numbers, `destination:ref` tag as tagged, e.g. `"I 885 North"`; `""` if none or graph older than 1.1 |
| `exit_ref` | string | exit number for `off_ramp`, and for `fork` / `keep` when the branch leaves a numbered junction; `""` if none |
| `roundabout_exit` | int | for `roundabout` only: 1-based exit number |
| `road` | string | (1.1) what the driver reads for the road taken: motorways by `ref`, other roads by `street_name`, else `ref`; refs formatted `I-40`, `US-15 / US-501`, with a direction only when a sign gives it (see below); `""` if unnamed |
| `instruction` | string | ready-to-speak text, e.g. `"Take exit 279B for I-885 N toward Durham Freeway"`; see "Instruction text" |
| `lane_guidance` | object | `null` when the approach has no `turn:lanes` data |
| `hard` | list of string | (1.16) which hard kinds this maneuver is (`left_across_traffic`, `merge`, `large_intersection`, see `route.hard_turns`); absent when none |

### Instruction text (en-US, 1.1)

The issue-level vocabulary maps onto `type` + `modifier`: straight is `continue` with `straight`; slight / normal /
sharp left and right are `turn` with that modifier; fork keep left/right is `fork` or `keep` with `slight_left` /
`slight_right` (the side relative to the nearest other branch, not the sign of the bearing change). Since LB-029 an
`off_ramp` that leaves within 45 degrees of another branch gets its modifier the same way.

| `type` | Text |
|---|---|
| `depart` | `Head <compass>[ on <road>]` |
| `turn` | `Turn <modifier, e.g. slight left>[ onto <road>]` (a slight turn says `Bear`, a sharp one `Make a sharp`), or `… to stay on <road>` (see "Staying on a road") |
| `continue` | `Continue[ onto <road>]` |
| `u_turn` | `Make a U-turn[ onto <road>]` |
| `off_ramp` | `Take exit <exit_ref>` (or `Take the exit`) + sign, else `[ onto <road>]` |
| `on_ramp` | `Turn left onto the ramp` / `Take the ramp on the right` / `Take the ramp` + sign; with no sign, the ramp is named by the road of the merge it leads to, over ramp splits and unnamed pieces within 1.5 km (else its own): `Turn right onto the NC-147 ramp`, `Take the NC-147 ramp on the left` |
| `fork`, `keep` | `Keep <left or right>[ to take exit <exit_ref>]` + sign, else `[ onto <road>]`; a `fork` says `Keep <left or right> at the fork …`; a `keep` with no sign and no exit number may say `Keep <left or right> to stay on <road>` |
| `merge` | `Merge[ onto <road>]` |
| `roundabout` | `At the roundabout, take the <n>th exit` + sign, else `[ onto <road>]`; a sign with no route number keeps the road: `… exit onto <road> toward <destination>` |
| `arrive` | `Destination ahead` (shown while approaching; on arrival the app says `You have arrived`) |

- **Exit number on a `fork`:** the number is the junction's, so both arms carry it. It is kept (in `exit_ref` and the
  text) only when the arm taken is signed and the other arm with that number is not.
- **Direction words:** a `continue` onto the same street with only the leading North / South / East / West added,
  dropped or changed is folded into the maneuver before ("Broadway" / "North Broadway"; "Street" / "North Street" are
  two streets, and so are "North Street" / "South Street").
- **Staying on a road:** a `turn` or unsigned `keep` says `to stay on <road>` when the last maneuver's `road` and the
  edge driven up to it (not a ramp) are both that road, by name or by every route number in it.
- **Historic routes:** a ref marked `Hist` or `Historic` (`US 99 Hist`) is left out of `ref`, `destination_ref`, `road`
  and `instruction`.
- **End of road:** a left or right `turn` off a named street (road class 1-7, not a ramp) that stops in a T starts
  `At the end of the road, turn …`. Every road at the junction counts, one-way streets flowing towards the car too, and a
  staggered junction (under 40 m) does not count as an end. Private and no-access roads are not in the graph. In a graph
  joined from cells it is left out wherever a road may not be loaded.
- **Sign:** `[ for <destination_ref>][ toward <destination>]`, each `;` list joined with ` / `.
- **Refs:** `I 40` becomes `I-40` (one to three capitals, a space, a digit), and a trailing `North` / `South` / `East` / `West` becomes `N` / `S` / `E` / `W`.
- **Direction on a road ref** comes only from a sign, never from the bearing. It is taken from `destination_ref` of this
  maneuver or, for a `merge`, of the ramp maneuver before it: `I 40` + sign `I 40 East` gives `I-40 E`.
- **Tiny maneuvers:** a `turn` / `continue` / `u_turn` followed within 30 m by another of these is one maneuver
  (crossing a median, a short unnamed connector), with the combined angle; two turns that add up to 170 degrees or more
  are a `u_turn`. A left-then-right jog stays two maneuvers.
- `options.units` does not change any text yet: instructions carry no distances.

### Lane guidance

Describes the lanes on the approach to the maneuver, **left to right as seen by the driver**.

| Field | Type | Notes |
|---|---|---|
| `lanes` | list | one entry per lane |
| `lanes[].indications` | list of string | values from [graph.md](graph.md) `LANES`: `through`, `left`, `slight_left`, `sharp_left`, `right`, `slight_right`, `sharp_right`, `reverse`, `merge_to_left`, `merge_to_right`, `none` |
| `lanes[].valid` | bool | this lane allows the maneuver |
| `lanes[].preferred` | bool | among valid lanes, the one(s) that also set up the next maneuver; at least one valid lane is preferred. The Swift engine sets it equal to `valid`, then narrows it by looking at the next maneuver (LB-067, "Lane moments") |
| `lanes[].active_indication` | string | the indication used by this maneuver, or `null` if not valid |
| `starts_at_m` | number | distance before `location` where these lanes begin (start of the tagged way on the route, at most `distance_before_m`); `0` if unknown |
| `source` | string | `"osm_turn_lanes"` in v1 |

How the Swift engine fills it (LB-029):

- **Which lanes.** It uses the `turn:lanes` of the edge that reaches the junction. OSM lanes describe the end of the
  tagged way, so they are used only if that way ends at the junction, or within 30 m after it (a slip lane leaving
  just before the stop line).
- **Which lanes are valid.** The engine matches the maneuver's indication, best tier first:
  - straight: `through` or `none`;
  - a normal turn: the same side, else `slight_*` or `sharp_*` on that side;
  - a slight or sharp turn: that indication, else the normal turn on that side;
  - U-turn: `reverse`;
  - merge: every `through`, `none` or `merge_to_*` lane.
- **Keep or fork onto the main line.** It also accepts `through` or `none`, but only if some lane marks the other
  branch on the other side.
- **When it is `null`.** `none` never counts as a turn and a lane with only `merge_to_*` is not valid for one, so the
  engine does not guess. `lane_guidance` is `null` when:
  - nothing matches;
  - a value is unknown;
  - there are no tags;
  - the maneuver is `depart`, `arrive` or `roundabout`;
  - the maneuver is an on- or off-ramp with modifier `straight` (no side to match).

### Lane cues (1.17)

Three things the painted-lane data does not cover. All optional, and absent from older engines.

| Field | Type | Notes |
|---|---|---|
| `maneuver.lane_advice` | object | only on a left or right turn (not a slight one), on-ramp or off-ramp whose approach has **no** `turn:lanes`, and two lanes or more going that way (or, for a left turn, one lane and a shared centre turn lane): `side` (`left`, `right`), `lanes`, `center_turn_lane`. It is the rules of the road, not paint: callers say so |
| `maneuver.lane_after` | string | `left` or `right`: the side to move to after this turn, when the next turn is to the other side 40 to 250 m on and the road turned onto has two lanes or more |
| `route.lane_traps` | list | lanes a driver going straight on has to be out of: `distance_m`, `geometry_index`, `location`, `kind` (`turns_off`: the lanes turn off or exit and the road has fewer lanes to go on in than before them; `ends`: `merge_to_*`), `side`, `count`, `lanes` (indications, left to right). A turn pocket added beside the through lanes is not one, and without a lane count before the tagged stretch nothing is claimed. Traps on the same side within 150 m are one |

The preferred lane (`lanes[].preferred`) is also narrowed when the next maneuver has no lane data but turns left or right
within 400 m (`nextTurnWindowM`), looking past `continue`.

### Lane moments (1.8, LB-067)

A lane moment is a stretch before a freeway exit (`off_ramp`) or fork (`fork`, `keep`) where the driver should be in
particular lane(s). City turn bays are not listed yet. One entry per such maneuver that has `lane_guidance`, in route order.

| Field | Type | Notes |
|---|---|---|
| `maneuver_index` | int | the exit or fork in `maneuvers` |
| `kind` | string | `"exit"` or `"fork"` |
| `location`, `road`, `exit_ref` | | copied from the maneuver |
| `lane_count` | int | lanes in `lane_guidance` |
| `target_lanes` | list of int | 0-based from the left: the lanes with `preferred` true |
| `side` | string | `"left"`, `"right"` or `"middle"` |
| `start_before_m` | number | metres before `location` where the driver should hear the advice: 805 m (0.5 mi), cut short by the previous maneuver (`distance_before_m`), or by a lane on the same side that leaves or ends before `location` (`route.lane_traps`: the advice starts past it); rounded to 10 m (LB-089: no longer cut by where the tagged lanes begin) |
| `lanes_from_m` | number | (LB-089; absent in older routes) how far back the lane count is known, at most `start_before_m`: draw lanes within it, say only `phrase` before it. See "Carrying the advice back" |
| `chained_to_previous` | bool | the previous maneuver is closer than 805 m (back to back) |
| `phrase` | string | en-US, e.g. `"right lane from 0.5 mi"`, `"two left lanes from 0.3 mi"`, `"left lane from 1000 ft"` (miles from 0.2 mi, else feet to 100) |

- **Preferred lanes (lookahead).** If the next maneuver is within 805 m and has `lane_guidance` that needs one side of
  its road (valid lanes are all nearer the left edge, or all nearer the right edge), the leftmost (rightmost) valid lane
  of this maneuver is the only one `preferred`. If the next maneuver needs no side (all lanes valid, or the middle), or
  has no lane data, every valid lane stays preferred. `valid` is never changed.
- **Carrying the advice back (LB-089).** OSM `turn:lanes` often begin only tens of metres before the gore, so the
  target-lane advice is carried back along the route's previous edges (same road) up to `start_before_m`. The walk stops
  at the first edge with no lane count (`turn:lanes` count, else `lanes`; nothing is guessed), at an edge of a different
  kind (ramp against mainline), and at a count change it cannot map. When the count changes it maps by side: the
  exit-side lanes stay exit-side, so a left or right target carries over any upstream road with at least two lanes and
  more lanes than the target uses; a middle target does not. `lanes_from_m` is how far this reached; where the approach
  has no lane count at all it stays at the length of the tagged way and the app says only `phrase`
  ("right lane from 0.5 mi"). `target_lanes` and `lane_count` always describe the lanes at the exit. Lane corridors
  already follow lane counts back to the previous maneuver (up to 1 km), so `approach_m` is at least `lanes_from_m`.
- **No moment** when there is no `lane_guidance` (nothing is guessed), or every lane is preferred (nothing to say).
- **Estimate below 80%.** The engine does not know the driver's lane. The app decides with the lane estimate (LB-069):
  at 0.8 or more draw the lanes; below that (or unknown) draw none, ease back to normal navigation and still say
  `phrase`. `laneDisplay(_:confidence:)` in `LaneMoments.swift` is that rule.

### Lane corridors (1.10, LB-066)

Lane geometry for the lane stage (concept UI-1): the road around a lane moment drawn as lanes, for about 1 km before
it. The engine gives shapes and paint; the app picks colours for the iPhone's Light or Dark appearance, the camera,
and whether to draw the lanes at all. Coordinates are `[lon, lat]` (6 decimals), like `geometry`, so each list can
go into a MapLibre GeoJSON source as it is.

**Which maneuvers get one.**

| Maneuver | `kind` | `level` |
|---|---|---|
| `off_ramp`, `fork`, `keep` with `lane_guidance` | `exit` (the route takes a ramp off a road that is not one), else `fork` | `full` |
| the same without `lane_guidance`, when the approach has a `lanes` count of 2 or more and the maneuver a side | as above | `count_only` |
| any other maneuver with `lane_guidance`, except `merge` | `turn` | `full` |

None for `depart`, `arrive`, `merge`, `roundabout`, a turn without turn:lanes (city turn bays come later), or an
approach edge whose lane count is unknown.

| Field | Type | Notes |
|---|---|---|
| `maneuver_index` | int | index into `maneuvers` (with `waypoints`, into the joined list; each leg's corridors are built on that leg) |
| `kind` | string | `exit`, `fork` or `turn` (table above) |
| `level` | string | `full`: target lanes from `lane_guidance`, with sign arrows. `count_only`: lanes from the `lanes` count, no arrows; `target_lanes` are the likely lanes: as many as the branch has (else 1), on the maneuver's side |
| `lane_width_m` | number | 3.6 in v1 (the graph has no `width` or `width:lanes`) |
| `approach_m` | number | corridor length before `location` |
| `after_m` | number | along the route after `location`: up to 300 m, or to the next maneuver; `0` for a turn |
| `target_lanes` | list of int | approach lanes at the junction (0 = leftmost) to be in; for `full`, the `preferred` lanes of `lane_guidance` (so they match `lane_moments[].target_lanes` for the same maneuver). Lanes that are `valid` but not preferred are drawn as ordinary lanes and still feed the branch |
| `lanes` | list | lane strips, below |
| `markings` | list | painted lines, below |
| `gore` | object | `exit` and `fork` only, when the two branches part within `after_m`: `polygon` (closed ring) from where the facing lane edges part to where they are 8 m apart (about the physical nose), and `nose` (the point there) |
| `arrows` | list | `full` only: one per lane at 30, 100, 200, 350, 500, 750 and 950 m before the stop line or split, on the stretch the turn:lanes are tagged on (`lane_guidance.starts_at_m`): `lane`, `indications`, `active_indication` (as in `lane_guidance`), `target`, `at` (lane centre), `bearing_deg` (direction of travel), `distance_before_m` |
| `osm_way_ids` | list of int | the OSM ways the corridor is built from (approach, route branch, other branch) |

`lanes[]`: `branch` (`approach` up to the junction, `route` the branch taken after it, `other` the branch not
taken), `index` (approach: lane at the junction counted from the left, so the numbers match `lane_guidance` and
`target_lanes`; a lane that starts or ends before the junction continues the numbering, so it can be negative or at
least the lane count; branches: 0 = leftmost), `target`, `centerline` (direction of travel; for a "you vs target"
path) and `polygon` (closed ring). The `route` lanes are all `target`. A lane can appear twice when the lane count
dips in between.

`markings[]`: `type`, `style` (`solid`, or `dashed`: 3 m dash, 9 m gap, as in the prototype), `color` (paint:
`white` or `yellow`) and `line`:

| `type` | Where |
|---|---|
| `edge` | outer edges of the approach and of each branch. The approach's left edge is yellow on a motorway or trunk and on a two-way road (its centre line); so is the left edge of a motorway branch to the left of the route |
| `lane_line` | between neighbouring lanes, dashed |
| `split_line` | between the target lanes and the others: solid for the last 70 m before the junction (when no lane serves both branches) and on to where the gore starts |
| `gore_edge` | the two sides of the gore |
| `lane_end` | across a lane that ends before the junction, where its taper starts |
| `stop_line` | `turn` only: across the approach lanes, where the corridor ends |

**How the geometry is built.**

- **Approach.** Every route edge from the junction back to 1 km, the previous maneuver, or the first edge with no
  lane count, whichever comes first. Lane count per edge: the turn:lanes count where tagged, else `lanes`.
- **Placement.** The graph has no `placement` tag, so lanes are placed by the OSM rule for an untagged way. A one-way
  way runs down the middle of its lanes. A two-way way runs down the middle of the whole road: this direction's lanes
  start `(lanes back - lanes here) / 2` lane widths right of it (0 when the other direction's count is unknown).
- **Lane count changes.** Lanes keep their number from the side away from the maneuver. A lane is gained or lost on
  the maneuver's side, which fits an auxiliary lane that becomes the exit lane. Offsets and the gained or lost lane's
  width taper over 40 m.
- **Split.** An OSM ramp leaves from the main way's centre line, so the branch lanes start where their approach lanes
  are and blend onto their own way. The blend runs until the two ways are half of both widths apart (30 to 250 m).
  Lanes of the route branch spread over the target lanes; the other branch's lanes spread over the lanes that serve
  it (LB-029 rules), else the non-target lanes. One lane can feed both branches, for example `through;slight_right`.
  The branch not taken follows the same way, else the straightest continuation, for 300 m.
- **Turns.** Lanes end at a stop line before the junction node. The distance back is half the widest crossing road
  (unknown counts as 2 lanes) plus 2 m, between 4 and 25 m. Nothing is drawn through or after the junction.
- **Size.** Lines are simplified to 0.1 m, so a straight lane costs a few points.

**Display rule (app).** Draw the lanes only while the lane estimate (LB-069) holds at least 80% on one lane
(`laneDisplay` in "Lane moments"). Below that, draw no lanes and ease back to normal navigation. The route line
(`geometry`) keeps the road and ramp curve, and the text says which lane the exit uses (`lane_moments[].phrase`). There is no overhead sign; arrows are
drawn on the lanes and in the lane ruler.

### Speed limits (1.2)

One entry per stretch with the same posted limit, in route order. Stretches without a `maxspeed` tag are **not
listed** (the engine's class-default speeds are not posted limits): a gap means unknown.

| Field | Type | Notes |
|---|---|---|
| `from_m`, `to_m` | number | distance from the route start, metres, 0.1 m |
| `value` | int | the limit in force at `departure_time`, in `unit` |
| `unit` | string | `"mph"` or `"km/h"`, as posted (graph.md edge flag 11, or the country before graph 1.2). Not changed by `options.units` |
| `source` | string | `"maxspeed"`, or `"maxspeed:conditional"` when an active rule below set `value` (e.g. a school-hours limit) |
| `conditions` | list | every `maxspeed:conditional` rule on the stretch: `{value, unit, when, active}`. `when` is the tag's condition text (`"Mo-Fr 07:00-09:00"`); `active` is whether it holds at `departure_time` for this vehicle, `null` when the graph could not parse it (`school`, holidays, `wet`): such a rule never changes `value` |

Like conditional restrictions, the whole route is evaluated at `departure_time` (with `waypoints`, each leg at its own departure time, see `waypoints`).

### Road features (1.2)

| Field | Type | Notes |
|---|---|---|
| `type` | string | `stop`, `give_way`, `traffic_signals`, `level_crossing`, `traffic_calming`, `hazard`, `speed_camera` (graph.md `FEATURES`), or a vehicle limit: `maxheight`, `maxwidth`, `maxlength`, `maxweight`, `maxweight_hgv`, `maxaxleload` |
| `distance_m` | number | from the route start to the feature, or to the start of a limit |
| `length_m` | number | `0` for point features; for a limit, the length of the stretch it covers (consecutive edges with the same value merge) |
| `location` | coordinate | the feature, or the start of the limit |
| `applies_to` | string | `"this_direction"` (tagged for the route's direction, and every limit), `"all"` (all approaches: signals, level crossings, calming, all-way stops), `"unknown"` (no direction tag) |
| `detail` | string | tag value worth showing: `all` / `minor` for a stop, `hump`, `animal_crossing`, `full` (crossing barrier), the camera's `maxspeed`; `""` if none |
| `value`, `unit` | number, string | limits only: metres (`"m"`) or kilograms (`"kg"`); `null` otherwise |
| `osm_way_id` | int | way the feature or limit is on |

- **Direction.** A stop, give-way, signal, hazard or camera tagged for the other direction is never listed. An
  **untagged** stop or give-way is listed (`applies_to: "unknown"`) only when it is in the half of its edge nearer the
  end the route drives to, and, when it sits on the junction itself, only if no less important road (higher
  graph.md `road_class`) meets that junction: on a primary road crossing a residential street, the untagged stop is
  the residential street's. Other untagged features are listed as `unknown`.
- **Vehicle limits** are listed only for the request's vehicle: every limit for an `hgv`, else only the limits whose
  dimension the request gave (`height_m` for `maxheight`, `weight_kg` for `maxweight`, ...). A car request without
  `vehicle` gets none. The route already avoids limits the vehicle breaks, so these are the ones it fits under.
- Features behind the origin or past the destination on the first and last edge are left out.

### Warning

| Field | Type | Notes |
|---|---|---|
| `code` | string | table below |
| `message` | string | human-readable, English |
| `location` | coordinate | where it applies, or `null` |
| `maneuver_index` | int | maneuver it is attached to, or `null` |
| `osm_way_id` | int | way involved, or `null` |

| Code | When |
|---|---|
| `restriction_detour` | the route avoids a road the vehicle may not use, and the unrestricted route would have used it. Message names the limit, e.g. `"Avoids S Gregson St: 12 ft 4 in clearance, vehicle 13 ft 0 in"`. |
| `conditional_assumed` | a conditional rule the graph could not parse was treated as applying (graph `parse = 1`) and changed the route |
| `conditional_window` | the route uses a road with a time-conditional ban for this vehicle that starts (or ends) within the next 60 minutes or the trip's duration, whichever is longer, after `departure_time` (up to 24 h). The route itself ignores it: `departure_time` is fixed for the whole route. |
| `destination_only` | origin or destination is on a destination-only road for this vehicle, or can only be left or reached over one (1.13; `osm_way_id` and `location` are that road's) |
| `far_snap` | origin or destination snapped more than 100 m away |
| `timed_road_avoided` | the route keeps off a road whose direction or access changes by the hour (reversible lanes, rush-hour one-way streets, streets closed at set times), and the unrestricted route would have used it. One warning per road name, e.g. `"Avoids Express Lanes: its direction changes by time of day"`. The list of such ways ships beside the engine (`Resources/timed_roads.txt`, made by `scripts/ww/timed_roads.py`); ways under the origin and destination stay open. |
| `timed_road_used` | the route uses such a road because there is no other way, going round would add more than 20 minutes, or the trip starts or ends on it. The message says what to check before turning onto it, and never says it is safe. |
| `unverified_limits` | an hgv request omitted a dimension, and the route avoids a road whose limit depends on it (see Missing dimensions). Message names the road and the field, e.g. `"Avoids Row 0: 12 ft 4 in clearance, vehicle height_m not given"`. |

### Alternatives (1.5)

The Swift engine (LB-050) uses the penalty method: it searches again with every edge of the routes found so far made
1.4 times slower, at most 8 extra searches, and keeps a candidate only if, in real (unpenalised) time:

- **not absurd:** its `duration_s` is under 1.3x the best route's;
- **meaningfully different:** the length of the directed edges it shares with the best route, and with every
  alternative kept before it, is under 70% of the shorter of the two routes;
- **no silly detours:** each stretch where it leaves the best route at a junction and rejoins it at another takes under
  1.3x the best route's own time between those two junctions (a jog round a block fails this), and it never U-turns
  onto the edge it arrived on.

It stops at the first candidate over 1.3x (penalties only grow, so later ones are rarely faster: on 200 NC trips this
loses 5 of 329 alternatives and saves about 40% of the time) or when a search returns a route it has seen. With an
`avoid_*` option the tests use the search weights, which include the avoid penalty; a kept alternative's `duration_s` is
also checked against 1.3x the best route's `duration_s`. Each
alternative is a complete route (maneuvers, warnings) under the same vehicle, options and departure time as the best.

## Live traffic (LB-199)

Additive fields, see [traffic.md](traffic.md):

| Field | Where | Notes |
|---|---|---|
| `traffic` | request | optional overlay `{"edges": [[edge_id, rel_pct], ...], "closed": [edge_id, ...], "age_s", "observed_at", "graph_built_at", "source"}`: live speed of some edges as a percent of free flow (1-100), and traffic closures, for this request only. Applied on top of `cost_model`, `intersection_costs`, `avoid_*`, `vehicle`, `waypoints` and `alternatives`. Omitted: the response is exactly as without this section. |
| `route.traffic` | response | only when the overlay was applied: `delay_s` (part of `duration_s` due to traffic), `typical_s` (= `duration_s - delay_s`), `profile` (`[metres from the start, delay so far]`), `covered_m`, `closed_edges`, `age_s`, `source`. The maneuvers' `duration_s` stay at typical speeds. On `route` and every entry of `routes`. |
| `meta.traffic` | response | `"live"`, `"stale"` (older than 30 min: ignored, `traffic_stale` warning) or `"ignored"` (another graph, bad age, or a departure over 60 min after `observed_at`: `traffic_ignored` warning); omitted without an overlay. |
| warning `traffic_closure` | response | the route uses an edge the overlay marks closed (closures cost a 10 h search penalty, not travel time). |

## Errors

`status` is `"error"`, `route` is absent, and `error` is `{"code": .., "message": ..}`.

| Code | When |
|---|---|
| `invalid_request` | missing or malformed field, coordinate out of range, negative dimension, bad `departure_time` |
| `unsupported_option` | `cost_model`, `language` or another option value this engine does not support |
| `out_of_region` | origin or destination is outside the loaded graph's `bbox` |
| `no_road_nearby` | no routable edge within 500 m of origin or destination |
| `no_route` | origin and destination are not connected even for a car |
| `no_legal_route` | a car route exists but every route breaks this vehicle's limits. `error.blocking` lists up to 5 `{osm_way_id, limit, value, vehicle_value, location}` that block it: first the roads that close in the origin or destination, if any, then those on the car route. The message names the end and the limit (1.13). |
| `cancelled` | the in-process caller cancelled the request (`CancelToken`, Swift API only: it is not a JSON field). It stops within a few ms, even inside a search, and returns no route and no partial `routes`. |
| `internal` | engine bug; message has detail |

`Engine.route` may be called from several threads: requests are served one at a time, and nothing a request produces is kept on the engine.

Routes are best effort. Predicted or inferred restrictions may only make a route more
cautious; they never open a road the map closes.

## Worked example

A 13 ft (3.96 m) box truck from Durham Station north to Duke Street, at 07:30 on a Tuesday.
S Gregson St (12 ft 4 in clearance) is avoided. Numbers are illustrative, not engine output.

Request:

```json
{
  "origin": {"lat": 35.99280, "lon": -78.90570},
  "destination": {"lat": 36.00290, "lon": -78.90640},
  "departure_time": "2026-12-15T07:30:00-05:00",
  "vehicle": {"height_m": 3.96, "weight_kg": 9000, "hgv": true},
  "options": {"units": "imperial"}
}
```

Response:

```json
{
  "status": "ok",
  "route": {
    "distance_m": 1520.4,
    "duration_s": 212.6,
    "geometry": {"type": "LineString", "coordinates": [
      [-78.905700, 35.992810], [-78.903950, 35.993600], [-78.903400, 35.996900],
      [-78.903300, 36.000100], [-78.906400, 36.002900]
    ]},
    "snapped_origin": {"lat": 35.992810, "lon": -78.905700},
    "snapped_destination": {"lat": 36.002900, "lon": -78.906400},
    "maneuvers": [
      {
        "type": "depart", "modifier": null,
        "location": {"lat": 35.992810, "lon": -78.905700}, "geometry_index": 0,
        "bearing_before_deg": 0, "bearing_after_deg": 62,
        "distance_m": 180.0, "duration_s": 27.1,
        "street_name": "West Ramseur Street", "ref": "", "road": "West Ramseur Street", "destination": "", "destination_ref": "", "exit_ref": "",
        "distance_before_m": 0,
        "instruction": "Head northeast on West Ramseur Street",
        "lane_guidance": null
      },
      {
        "type": "turn", "modifier": "left",
        "location": {"lat": 35.993600, "lon": -78.903950}, "geometry_index": 1,
        "bearing_before_deg": 62, "bearing_after_deg": 355,
        "distance_m": 1010.2, "duration_s": 139.0,
        "street_name": "North Duke Street", "ref": "", "road": "North Duke Street", "destination": "", "destination_ref": "", "exit_ref": "",
        "distance_before_m": 180.0,
        "instruction": "Turn left onto North Duke Street",
        "lane_guidance": {
          "lanes": [
            {"indications": ["left"], "valid": true, "preferred": true, "active_indication": "left"},
            {"indications": ["through"], "valid": false, "preferred": false, "active_indication": null},
            {"indications": ["through", "right"], "valid": false, "preferred": false, "active_indication": null}
          ],
          "starts_at_m": 120.0,
          "source": "osm_turn_lanes"
        }
      },
      {
        "type": "turn", "modifier": "left",
        "location": {"lat": 36.000100, "lon": -78.903300}, "geometry_index": 3,
        "bearing_before_deg": 358, "bearing_after_deg": 300,
        "distance_m": 330.2, "duration_s": 46.5,
        "street_name": "West Main Street", "ref": "", "road": "West Main Street", "destination": "", "destination_ref": "", "exit_ref": "",
        "distance_before_m": 1010.2,
        "instruction": "Turn left onto West Main Street",
        "lane_guidance": null
      },
      {
        "type": "arrive", "modifier": null,
        "location": {"lat": 36.002900, "lon": -78.906400}, "geometry_index": 4,
        "bearing_before_deg": 300, "bearing_after_deg": 0,
        "distance_m": 0, "duration_s": 0,
        "street_name": "", "ref": "", "road": "", "destination": "", "destination_ref": "", "exit_ref": "",
        "distance_before_m": 330.2,
        "instruction": "Destination ahead",
        "lane_guidance": null
      }
    ],
    "speed_limits": [
      {"from_m": 0, "to_m": 180.0, "value": 25, "unit": "mph", "source": "maxspeed", "conditions": []}
    ],
    "road_features": [
      {"type": "stop", "distance_m": 176.3, "length_m": 0, "location": {"lat": 35.993580, "lon": -78.903990},
       "applies_to": "this_direction", "detail": "", "value": null, "unit": null, "osm_way_id": 8011234},
      {"type": "maxheight", "distance_m": 180.0, "length_m": 420.5, "location": {"lat": 35.993600, "lon": -78.903950},
       "applies_to": "this_direction", "detail": "", "value": 4.11, "unit": "m", "osm_way_id": 8012345}
    ],
    "warnings": [
      {
        "code": "restriction_detour",
        "message": "Avoids S Gregson St: 12 ft 4 in clearance, vehicle 13 ft 0 in",
        "location": {"lat": 35.999119, "lon": -78.910099},
        "maneuver_index": null,
        "osm_way_id": 165260269
      }
    ]
  },
  "meta": {
    "engine_version": "0.1.0",
    "graph": {"region": "north-carolina", "osm_timestamp": "2026-12-14T21:21:00Z", "built_at": "2026-12-15T10:00:00Z"},
    "cost_model": "base",
    "compute_ms": 3.2
  }
}
```

Error example:

```json
{
  "status": "error",
  "error": {
    "code": "no_legal_route",
    "message": "every route breaks this vehicle's limits; the first on the way is Main Street: 12 ft 4 in clearance, vehicle 14 ft 9 in",
    "blocking": [{"osm_way_id": 165260269, "limit": "maxheight", "value": 3.75, "vehicle_value": 4.5, "location": {"lat": 35.99, "lon": -78.9}}]
  },
  "meta": {"engine_version": "0.1.0", "graph": {"region": "north-carolina", "osm_timestamp": "2026-12-14T21:21:00Z", "built_at": "2026-12-15T10:00:00Z"}, "cost_model": "base", "compute_ms": 41.0}
}
```
