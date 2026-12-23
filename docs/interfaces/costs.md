# Turn and intersection costs (`options.intersection_costs`)

**Status: v2** (LB-197; NAV-3 added typical speeds by road class, place and hour). The base cost model's time lost at turns, traffic signals, stop and give-way signs and on town
streets, on top of the graph's speed-limit `weight_ms` ([graph.md](graph.md)). On by default
since route.md 1.11 (LB-198, the regression suite is recorded under it); `options.intersection_costs: false` turns it off
([route.md](route.md) 1.9). `Engine.prepare()` builds the model (about 1 s on the NC graph) so the first request does not. Code: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/TurnCosts.swift`
(model) and `SearchTurns.swift` (search). No graph format change: everything comes from graph 1.2+ sections that exist
already (`FEATURES`, `NODE_FLAGS`, `EDGES`, `METADATA.country`).

## Model

```
edge_ms  = weight_ms x typical[class, town or country, hour]
         + traffic_signals_s                         (a signal on this approach)
         + stop_s | all_way_stop_s | give_way_s      (a sign on this approach; the largest if several)
turn_ms  = angle cost(bearing change, side of road)  (at a junction: 3 or more neighbouring nodes)
         + u_turn_s                                  (turning back along the piece just driven)
         + service_penalty_s                         (from another class onto a service road)
duration = sum(edge_ms) + sum(turn_ms)
```

Both parts count in the search and in `route.duration_s`, `routes[*].duration_s` and each maneuver's `duration_s` (a
turn counts in the maneuver it starts). A partial first or last edge pays an end-of-edge delay in full when it reaches the
junction, and not at all when it stops before it.

**Turns.** The angle is the change in bearing from the last 10 m of the edge driven to the first 10 m of the next.
The cost is OSRM's sigmoid (`car.lua` `process_turn`): `turn_penalty_s / (1 + exp(-(13/b) a/180 + 6.5 b))` for a turn
away from oncoming traffic, `turn_penalty_s / (1 + exp(-(13 b) |a|/180 + 6.5/b))` for one across it, `b = turn_bias`,
plus `oncoming_penalty_s` tapered by `1 / (1 + exp(-(13 |a|/180 - 3.25)))` across oncoming traffic (not on roundabouts).
So straight on is about 0, a right turn costs less than a left turn in a right-hand-traffic country, and a U-turn most.
**Driving side** comes from the graph's `METADATA.country` (left in GB, IE, IN, AU, NZ, JP, ZA and 35 more, see
`leftHandCountries`; everything else right) and can be forced with `driving_side`; a left-hand country mirrors the table.
A node with 2 neighbours is a bend in one road: going on costs nothing and turning round there is not allowed (origin and
destination already seed both directions of their road, so no route needs it). U-turns are allowed at junctions and dead
ends at `u_turn_s` plus the angle cost.

**Junction controls** (graph.md `FEATURES`, v1.2; `NODE_FLAGS` on older graphs):

- `traffic_signals` on an approach (`dir` 1 or 2) delays that edge once. A signal at the end of an edge under 30 m long
  that starts at another signal is the second half of one junction (a dual carriageway crossing mapped as two or four
  signal nodes) and is not charged again.
- `stop` and `give_way` tagged for the direction (`direction=forward/backward`, `dir` 1) or all directions (`dir` 2) delay
  that approach; `stop=all` uses `all_way_stop_s`. An **untagged** sign is placed as route.md "Road features" places it: on
  the half of the edge nearer the end the route drives to, and at a junction node only on the approaches of the least
  important roads (`minorApproach`). OSRM uses the same "a stop sign is near the junction it controls" heuristic.
- Level crossings, traffic calming and hazards are not costed.

**Typical speeds (NAV-3).** An edge is urban when the 0.01 degree cell (about 1 km2) of its start node has at least
`urban_junctions_per_km2` junctions per km2. Its speed-limit time is multiplied by `urban_time_factor[class]` and by the hour's
multiplier in `day_profile`; any other edge by `rural_time_factor[class]`, the same all day. Ramps (link roads) are the class `link`.
An urban edge is never cheaper than a rural one of its class at any hour. The cell router depends on that: where the `local`
cell is not loaded yet, junctions are missing and a town looks like country, so its roads look faster, never slower, and the loop
fetches the cell if a route wants to go there.

- **Source.** The numbers are computed by `ml/typical/typical_speeds.py` from public measurements: FHWA's national median speeds
  on the National Highway System (level) and the open data of Austin, Chicago and New York (shape of the day). They ship as the
  defaults of `IntersectionParams`; nothing is looked up at run time and no key is needed. `ml/typical/README.md` has the method,
  the licences and how to refresh them. TomTom is only the yardstick they are measured against (`results/nav/NAV-3.md`).
- **Hour.** The local time at the origin at `departure_time`: `METADATA.timezones`, and in a graph joined from cells of several zones the
  one whose standard time fits the longitude of the origin. The multiplier is the mean of the profile over the time the trip
  takes (straight line at 70 km/h), so a long drive that starts in a peak is not priced as if the peak lasted all day. It is
  rounded to steps of 3% so that nearby departures share one weight table; the last two tables are kept.
- **Minor-road preference (route choice only).** The search adds `minor_road_s_per_km` (15 s) for each km of unclassified, residential, living street, service or track road, so a back-road
  shortcut is taken only when it saves more than that. It is never part of `duration_s`, a maneuver's time or a detour's time, like the `avoid_*` penalties. A route can therefore be slightly
  slower than the fastest one the model knows.
- **Heavy trucks (`vehicle.hgv`) choose their route as before NAV-3.** The search minimises LB-197's times (`IntersectionModel.TruckChoice`: urban at 25 junctions per km2, 1.15 on tertiary and
  unclassified, 1.25 on residential, living street and service, 2 s per signal, the same all day, no minor-road preference), and the chosen route is reported at the times described here. So an
  alternative can be reported a little faster than a truck's first route. With `cost_model: learned` the learned times do both.
- **No `departure_time`:** midday. The engine does not read the clock for this, so a request without a time has one answer.
- **Live traffic** is a share of free flow, so it is applied to the time at the profile's emptiest hour and used where it is slower than
  the typical time; the usual slowdown of the hour does not count twice.

## Constants

Defaults in `IntersectionParams` (tuned in LB-197 on the even-numbered half of the 500 LB-192 trips against Valhalla, and
reported on the odd half: [results/rq/LB-197.md](../../results/rq/LB-197.md)). An engine can be started with other values
(`Engine(graphPath:intersectionParams:)`, CLI `--intersection-costs <json>`, any subset of the keys).

<!-- constants:start -->
| Constant | Value | Starting point and why |
|---|---|---|
| `turn_penalty_s` | 10 | OSRM 7.5. The sigmoid's maximum: about 0 straight on, 2.8 s for a 90 degree right, 7.2 s for a 90 degree left before the oncoming term |
| `turn_bias` | 1.075 | OSRM, unchanged |
| `oncoming_penalty_s` | 4 | OSRM 2; a left across oncoming traffic at a junction (90 degrees: +3.9 s, so a left is about 11 s against 2.8 s for a right) |
| `u_turn_s` | 40 | OSRM and Valhalla 20; "U-turn heavy": a U-turn at a junction costs 50 to 54 s with the angle cost. Turning round mid-road (a bend node) is not allowed at all |
| `service_penalty_s` | 15 | Valhalla `kDefaultServicePenalty` 15 s; entering a service road from another class |
| `traffic_signals_s` | 2 | OSRM and Valhalla 2 s. 3, 5 and 8 s were tried: each lowered route agreement with both references (share of trips at >=80% overlap fell about 2 to 6 points) for little time gain; the urban factor closes the city gap instead |
| `stop_s` / `all_way_stop_s` / `give_way_s` | 3 / 4 / 1 | OSRM 2 / 2 / 1 |
| `urban_junctions_per_km2` | 25 | 40 marked too few town streets (city ratio 0.96) |
| `urban_time_factor` | tertiary and unclassified 1.15, residential, living_street and service 1.25 | LB-192: Lowbridge's median city speed was 59 km/h against Valhalla's 51 (factor 1.16); 1.1 / 1.15 left city at 0.96 |
| driving side | from `METADATA.country`; NC: right | |
<!-- constants:end -->

## Learned costs on top

With `cost_model: "learned"` ([speeds.md](speeds.md)) the learned edge weights replace the speed-limit time, the urban
slowdown and the signal delay, because the learned factors and `signal_penalty_s` were fitted to stand in for them; the
stop and give-way delays (which the learned model has no term for) and every turn cost are added on top. The learned
per-trip constant is unchanged.

## Search

Edge-based: one search state per directed edge ("arrived over e" forward, "leaving over e" backward), so a turn's cost is
exact and the search stays a shortest path on the edge-expanded graph. Turn restrictions (via node and via way) are
checked as in the search without the option. It is goal-directed (bidirectional A* with the average of the straight-line
potentials to both ends, divided by the fastest straight-line speed any edge allows, so the reduced costs stay
non-negative and the optimum is the same as plain Dijkstra's). `IntersectionCostTests` checks it against an independent
one-directional edge-based Dijkstra on the Durham graph. Ties break the same way on every run: the result is
deterministic.

**Detours (LB-094).** `Engine.detours` and the along-route and fuel-stop searches built on it use the same model when the request
has `options.intersection_costs: true`: the two detour searches are edge-based like the route search (state = edge, every turn
pays `turn_ms`, turn bans and forbidden bend U-turns hold), run over the same edge weights (signals, stops, urban slowdown,
learned factors), and the route's own time includes its turns. A detour is then the re-route through the stop minus the route
within a few percent (the re-route may also turn at the stop itself, which a detour does not count). Without the option the
detour search is unchanged. Pass the same `request` the route was made with.

What does not use turn costs: the horizon and the arrival-time estimator in the app use edge times as before.
