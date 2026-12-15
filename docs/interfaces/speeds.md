# Learned speed factors (`speed_factors.json`) v1

Per-road-class, per-time-band multipliers on speed-limit travel time, written by the travel-time model
(`ml/traveltime/run.py`, LB-015) and read by the engine for `options.cost_model = "learned"`
([route.md](route.md)). The engine reads the file exactly as the model writes it; there is no conversion step.

> **Placeholder.** The shipped file is fitted on Porto taxi trips (Europe/Lisbon). It is a stand-in until US
> trip data is found. Do not read its numbers as US speeds.

## Cost formula

```
edge_ms  = max(1, round(weight_ms * factor[class(edge)] + signal_penalty_s * 1000 * [edge ends at a signal]))
duration = sum(edge_ms over the route) + trip_constant_s
```

`weight_ms` is the graph's speed-limit time (graph.md). Search minimises the sum of `edge_ms`. The trip
constant is the same for every route, so it does not affect route choice; it is added to `route.duration_s`
only. **The factors are only valid together with the constant:** they were fitted as
`ETA = constant + signals * penalty + sum(factor * speed-limit time)` (LB-015), so the constant carries pickup
and drop-off time that the factors would otherwise absorb.

**With `waypoints` (LB-051) the constant is added once per trip, not once per leg** (LB-104): a trip with stops is
still one pickup and one drop-off. Each leg is searched without it; it is added to leg 1's `duration_s`, so
`route.duration_s` = sum of the legs' search times + one constant, and `route.legs[*].duration_s` sum to it. The
constant comes from the band of the trip's departure time (the band of each later leg still sets that leg's factors).

## Fields used

| Field | Use |
|---|---|
| `version` | must be `1` |
| `classes` | factor class -> list of OSM `highway` values. Maps graph `road_class` (below) to a factor class |
| `bands_local_time.hours` | band name -> `[from_hour, to_hour)` in local time |
| `all_day.factor`, `.trip_constant_s`, `.signal_penalty_s` | fallback table, used for cells with too little data |
| `by_band.factor` | band (`weekday_night` ... `weekend_evening`) -> factor class -> factor |
| `by_band.trip_constant_s`, `.signal_penalty_s` | constant and signal penalty that go with the banded factors |
| `by_band.train_trips_with_30s_on_class` | training trips behind each (band, class) cell |

Other fields (`source`, `note`, `apply`, ...) are ignored. A file that fails to parse, has another `version`,
or lacks a positive factor for every class in `classes` is rejected as a whole.

## Mapping to graph road classes

The graph `road_class` codes (graph.md) map through the file's `classes` table by name:

| Graph `road_class` | Name | Factor class in the shipped file |
|---|---|---|
| 0, 1, 2, 3, 4 | motorway, trunk, primary, secondary, tertiary | the same names |
| 5, 6 | unclassified, residential | `local` |
| 7, 8 | living_street, service | `minor` |
| 9, 255 | track, other | none: factor 1.0 (speed-limit time) |

Link roads share the road class of their parent (the `link` flag is separate), which matches the file, where
`*_link` values sit in the parent's class. Directions are not distinguished.

## Time band

The band is picked once per request from `departure_time` (default: now) and applies to the whole route.

1. The instant is converted to **local time of the graph's region**: `METADATA.timezones[0]` (America/New_York
   for NC), not the offset written in the request. The factors are defined in local time, and one graph is one region.
2. `weekday` is Monday to Friday and `weekend` Saturday and Sunday; the hour is looked up in
   `bands_local_time.hours` (from inclusive, to exclusive). The band name is `weekday_midday`, etc.
3. Long trips are not re-banded as they progress (v1).

## Low-count cells

A (band, class) cell with fewer than **500** training trips (`CostModel.minCellTrips`) uses the `all_day`
factor for that class. With the shipped file that is 13 of 70 cells: every `trunk` cell (21-287 trips) and
`minor` on weekend am peak, pm peak and evening (335, 461, 446 trips).
The trip constant and signal penalty always come from the table of the band in use (`by_band`); the all-day
factors were fitted with a different constant (156.7 s vs 139.7 s), so a fallback cell is an approximation.

## With turn and intersection costs (LB-197)

`options.intersection_costs: true` with `"learned"`: the learned `edge_ms` above stays as it is (its factors and
`signal_penalty_s` replace the base model's speed-limit time, urban slowdown and signal delay, so signals are not counted
twice), plus the base model's stop and give-way delays and every turn cost ([costs.md](costs.md)). The trip constant is
unchanged.

## Signals

`NODE_FLAGS` bit 0 (`highway=traffic_signals`): an edge that ends at such a node pays `signal_penalty_s` once.

## Missing file

The engine is started with an optional speeds path (`Engine(graphPath:speedsPath:)`, CLI `--speeds <file>`).
With no path, an unreadable file or an invalid one, `learned` requests use speed-limit costs and report it
(see `cost_model_fallback` in route.md). Nothing else changes.

## Determinism

Weights are computed once per (graph, band) with plain arithmetic, rounded to whole milliseconds, and cached.
The search and its tie-breaking are unchanged, so the same request gives the same route.
