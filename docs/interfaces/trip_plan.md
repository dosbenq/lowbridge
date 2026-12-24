# Trip plan (voice trip planner solver)

**Status: v1.0** (LB-064). The trip solver turns a `TripRequest` ([trip_request.md](trip_request.md)) into a `Plan`. It is
deterministic: the same request, context, graph and search index give the same plan (timings aside). The language model never
sees the map. It parses speech into the request and reads the plan back, and the solver does everything in between. Swift only, no
UIKit: package `app/TripPlanner` (`LowbridgeTripPlanner`), which depends on `LowbridgeEngine` (routes),
`LowbridgeSearch` (names) and `LowbridgeAlongRoute` (stops along a route, [along_route.md](along_route.md)). The plan card is
#115.

## API

```swift
let solver = TripSolver(engine: engine, index: searchIndex)          // call from the queue that owns `index`
let ctx = SolveContext(now: Date(), timeZone: .current, currentLocation: here,
                       savedPlaces: ["home": SavedPlace(name: "Home", lat: .., lon: ..)],
                       vehicle: confirmedProfile /* optional */, profileIsHGV: false, costModel: nil)
let plan = try solver.solve(request, context: ctx)                   // Plan, Codable

// Outside an installed region the roads are graph cells (graph_cells.md). The solver takes any `TripRoads`: an `Engine`, or
// `RegionOrCellRoads` (the region graph inside its box, else `CellRouter.tripAnswer`). `indexAlong` gives the search data
// along a route when `index` only covers the ground around the start (the app loads the first 150 miles of the route).
let anywhere = TripSolver(roads: roads, index: searchIndex, indexAlong: { route in ... })

// a follow-up ("actually skip the coffee"): apply the model's TripEdit, then solve again
let next = try plan.request.apply(edit)                              // throws TripEditError.invalid for a bad index or clear+set
let plan2 = try solver.solve(next, context: ctx)
```

`TripRequest`, `TripEdit` and their parts are plain `Codable` structs that mirror trip_request.md one to one. When reading, an
omitted field, `null` and the default are the same. When writing, every field is written. `apply(_:)` follows the rules of
trip_request.md, "TripEdit": `clear` first, then `remove_stops`, then the other fields, and an added stop goes last. It is a port of
`apply_edit` in `scripts/voice/score.py`. The tests check it against `expected_result` of the 10 edit cases in
`tests/voice/requests.jsonl`.

Nothing in the solver reads the clock: `SolveContext.now` and `timeZone` define "today", "now" and every time in the plan, and
every engine request carries an explicit `departure_time`.

## Plan

| Field | Type | Notes |
|---|---|---|
| `status` | `"ok"`, `"conflict"`, `"needs_input"` | `conflict`: there is a plan, but at least one conflict below. `needs_input`: no plan (no destination, a name not found, no route) |
| `request` | TripRequest | the request that was solved, in canonical form (what a TripEdit applies to) |
| `origin`, `destination` | ResolvedPlace or null | |
| `stops` | list of PlannedStop | in visiting order |
| `legs` | list of PlanLeg | one more than `stops` |
| `total` | `{distance_m, duration_s, dwell_s, distance_mi, minutes}` or null | `duration_s` is driving time from the final route (no avoid penalty); `minutes` adds the dwell at stops |
| `day` | `"today"` or `"tomorrow"` | |
| `depart`, `arrive` | `"HH:MM"` or null | local, to the minute; `depart_iso`, `arrive_iso` are ISO 8601 with offset |
| `deadline` | PlanDeadline or null | only with `arrive_by` or `arrive_in_min` |
| `fuel` | PlanFuel or null | only with `fuel_range_mi` |
| `conflicts` | list of PlanConflict | best first is not implied; each has its own options |
| `notes` | list of string | short facts for the card or read-back ("Leave by 05:40 ...", "Vehicle size from the request: confirm it before navigating") |
| `route_request` | RouteRequest or null | the final route's request ([route.md](route.md)): stops as `waypoints` in plan order, each with `name` (matched name) and `number` (1...), avoid options, vehicle, `departure_time`. Navigation starts with it |
| `timing` | `{resolve_ms, stops_ms, order_ms, check_ms, total_ms, routes}` | for tests and benchmarks; `routes` counts engine route calls |

**ResolvedPlace** `{query, kind, match, name, context, lat, lon, osm, similarity, category}`. `query` holds the words as spoken
and `name` the place found, so the card can show "South Point Mall → The Streets at Southpoint". `match` is one of:
- `exact`: the search's own match, with a name equal to the words.
- `fuzzy`: found through a variant, or with a name that differs from the words.
- `category`, `brand`, `saved`, `current_location`.

`similarity` (0 to 1) is the name similarity (see "Resolving names").

**PlannedStop** `{request_index, place, where, detour_min, miles_from_origin, is_fuel}`.
- `request_index` is the stop's index in `request.stops`, which is what `TripEdit.remove_stops` refers to.
- `detour_min` is the clock minutes the stop added to the route it was searched on (`on_the_way` stops only). It comes from
  `AlongRouteStop.detour_real_min` (#179) and has no avoid penalty.
- `miles_from_origin` is the distance driven to the stop in the plan's order.

**PlanLeg** `{from, to, distance_m, duration_s, depart, arrive}` (`depart` is after the dwell at the stop the leg starts from).

**PlanDeadline** `{arrive_by, arrive_by_iso, buffer_min, spare_min, status}`. `spare_min` is the deadline minus the arrival, in
whole minutes of the times shown (negative means late). `status` is `on_time` (spare ≥ buffer), `tight` (0 ≤ spare < buffer) or `late`.

**PlanFuel** `{range_mi, safe_share, safe_range_mi, miles_to_fuel, trip_mi, status}`. `status` is one of:
- `ok`: the fuel stop is within the safe range.
- `not_needed`: no fuel stop, and the whole trip is within the safe range.
- `fuel_stop_needed`: no fuel stop was asked for, and the trip is longer than the safe range.
- `unreachable`: a fuel stop was asked for, and none fits within the safe range.

**PlanConflict** `{code, message, stop_index, options}`. `stop_index` indexes `request.stops`. There are at most 2 options, and
each is `{code, message, edit, candidate, arrive, spare_min}`. `edit` is a `TripEdit` when the option can be expressed as one: the
app applies it to `plan.request` and solves again, the same way as a spoken follow-up. `candidate` is a place, for options that
pick one.

| Conflict | When | Options |
|---|---|---|
| `no_origin`, `no_destination` | no current location and no start, or no destination | none (the app asks) |
| `place_not_found` | a name with no similar place (similarity < 0.5) | none: the driver says it again or types it |
| `saved_place_missing` | "home" / "work" not in `savedPlaces` | none |
| `no_route` | the engine found no route (its message is included, e.g. a vehicle limit) | none |
| `invalid_request` | the request fails trip_request.md "Validation" | none |
| `stop_unsupported` | no longer produced (charger stops are planned, see below) | `drop_stop` |
| `stop_not_found` | nothing of the category or brand on the way, or within 10 mi of the destination | `drop_stop` |
| `stop_too_far` | the best one adds more than 10 min (or lies beyond `within_mi` of the destination); it is still in the plan | `drop_stop` |
| `fuel_unreachable` | the fuel stop is beyond the safe range, or none was found within it | `fuel_first` (edit `order: best`, when the spoken order puts gas later), `use_stop` (the gas station nearest by road, if nearer) |
| `range_short` | `fuel_range_mi` given, no fuel stop, trip longer than the safe range | `add_fuel_stop` (edit `add_stops: [fuel]`, naming the station it would pick) |
| `deadline_missed`, `deadline_tight` | arrival after the deadline, or within the buffer | `drop_stop` (the stop whose removal saves most; first when it then makes it with the buffer), `leave_earlier` (edit `depart_at`; only when the driver gave a departure time or the plan leaves later than now), else `new_deadline` (edit `arrive_by` or `arrive_in_min` to the arrival plus buffer, rounded up to 5 min) |
| `deadline_passed` | the deadline is not after the departure | `new_deadline` (edit: clear the deadline) |

## Rules

- **Fuel safe share: 80%** (`SolverConfig.fuelSafeShare`). A fuel stop must be reached within 80% of the stated range, measured
  as miles driven from the origin to the stop in the plan's order. A trip without a fuel stop must fit within 80%, or the plan has
  `range_short`. A spoken range never adds a stop by itself (trip_request.md). The plan offers to add one. After the stop the tank
  is assumed full. A fuel stop is the `fuel` category, or a brand stop whose place is tagged `amenity=fuel` (a "Shell").
- **Deadline buffer: 10% of the driving time, at least 5 and at most 15 minutes** (`bufferShare`, `bufferMinMin`,
  `bufferMaxMin`). The arrival is the departure plus the final route's `duration_s` plus **5 minutes dwell per stop** (`dwellMin`).
  The route's legs each depart at their own time (#103), but the engine does not know about the dwell, so a later leg's departure
  inside the engine is early by the dwell. The plan's leg times include it.
- **Times.**
  - `depart_at` on `day`. One that has already passed today means leave now, with a note.
  - `depart_in_min` means now plus N. Otherwise the plan leaves now.
  - `arrive_by` on `day`; `arrive_in_min` means now plus N.
  - `tomorrow` with a deadline and no departure time: the plan leaves as late as the deadline, the dwell and the buffer allow (a
    `Leave by` note).
  - A deadline before the departure is `deadline_passed`. It does not roll over to the next day; the `day` field says which day.
- **Departure for routing:** every engine request (matrix legs, final route) carries the plan's departure.

## Solving

1. **Names** (origin, destination, `place` stops; see below). Saved words come from `savedPlaces`.
   - A `category` or `brand` destination ("the nearest hospital", "the nearest Walgreens") routes to the 5 nearest by straight
     line and takes the fastest.
   - A brand stop with a town ("Costco in Durham") is resolved as one named place.
2. **`near_destination` stops**: the nearest place of the category or brand to the destination, within 10 mi. If it is beyond
   `within_mi`, or beyond 2 mi when no `within_mi` was given, the plan has `stop_too_far`.
3. **`on_the_way` stops** (category or brand) use `AlongRoute.stopsAlongRoute`, ranked by search cost, with up to 30 min of detour
   searched and a corridor of `within_mi` when given:
   - `order: best`: on the base route (origin, the fixed stops in spoken order, destination).
   - `order: given`: in the spoken order, each on the leg from the stop before it to the next fixed stop or the destination.
   - A `fuel` stop only within the safe range: of the stations whose detour leaves the route within the safe range, the best detour
     among those the driver reaches within it **by road** (the station itself can be farther along its side road than where the
     detour leaves the route; a station well inside the range is accepted without checking). With none within the range, the best
     detour is kept and the plan has `fuel_unreachable` with the nearest station by road as an option (#186). Distances are compared
     at the 0.1 mi precision the plan reports, like `PlanFuel.status`.
   - A brand must match the name or the `brand` tag with similarity ≥ 0.5.
4. **Order.**
   - `order: best` with 2 to 4 stops: every order is tried (at most 24) on a leg matrix. That is one engine route per ordered pair of
     points, filled on demand: 20 routes for 4 stops, 6 for 2. The fastest total whose fuel stop is within the safe range wins.
     Ties within 1 s go to the order nearest the spoken one.
   - `order: given` and a single stop keep the spoken order.
   - With no feasible order, the fastest is kept and the plan has `fuel_unreachable`.
5. **Final route** with the stops as waypoints, in that order (one engine call, per-leg departures, #103). Legs, times and totals
   come from it.
6. **Checks**: fuel, then deadline. Each option is checked before it is offered: `drop_stop` on the leg matrix at the trip's
   departure, `leave_earlier` by shifting the plan. The `fuel_first` and `leave_earlier` edits, applied and solved again, clear the
   conflict (`SolverTests`).

## Resolving names

Speech recognition misspells names ("South Point Mall", "Few Kway Varina", "Carter Finlay Stadium"), and the parser does not
correct them (trip_request.md, "Misheard names"). `PlaceResolver` does this on top of the search index, which matches every
word, with the last word as a prefix.

1. Search the words as spoken (top 50 near the focus), plus every POI and named place within about 33 km of the focus whose
   name matches (`places(matching:)`). The second search matters because "southpoint" has 500 matches statewide, mostly addresses,
   and the mall is not in the top 50. If the best name similarity is ≥ 0.8, stop.
2. Otherwise, search variants in rounds, and stop when a round finds a name with similarity ≥ 0.8:
   1. "in" dropped, British and American spellings swapped (centre/center, theatre/theater, amphitheatre/amphitheater), two
      adjacent words joined ("south point" becomes "southpoint", "crab tree" becomes "crabtree").
   2. One word dropped (area and kind words such as "downtown" and "mall" first).
   3. Single words of 4 or more letters. This round runs only when nothing similar was found, because a common word is slow
      ("south" takes 0.4 s).
3. Rank every candidate:
   `score = kind × far × (0.6 × similarity + 0.15 × near + 0.05 × search score + 0.2 × kind-word match + prior × similarity)`.
   - A number the driver said that is not the first word ("terminal 2") and is missing from the name multiplies the similarity by
     0.85, so "RDU Airport terminal 2" prefers "Terminal 2" to "Terminal 1".
   - `similarity` = 0.4 × Dice of letter pairs + 0.4 × share of the core words' letter pairs in the name + 0.2 × share of spoken
     words that are words of the name. The letters are lowercased and folded (ph→f, qu→kw, c/q→k, z→s, y→i, doubled letters single,
     spellings unified), and "the", "at", "of" and an "in <town>" tail are left out.
   - `near` = 1 / (1 + km/20).
   - `far` = 1 / (1 + max(0, km − 50)/250): a place across the state counts for less.
   - Ties: a town or other named place whose name equals the words, within 150 km, is ranked above shops of the same name ("Burlington"),
     unless the words name a kind of place.
   - `prior` (#185), -0.1 to 0.12, added inside the brackets and scaled by `similarity` (so it settles near ties and cannot beat a
     clearly better name): `shop=mall` +0.12; theatres, arts centres, cinemas, hospitals, universities, museums and similar venues, and
     airports by name, +0.06 to 0.08; cities +0.08 and towns +0.06 (the index's static `rank` 90+ and 70+), neighbourhoods and
     hamlets -0.04; parking -0.1 and bus stations -0.08.
   - `kind` is 1 for POIs and places, 0.6 for streets, 0.5 for addresses (all 1 when the words start with a number).
   - The kind-word match is 1 when the words name a kind ("mall", "theatre", "hospital", "hotel") and the place's tags agree, so
     "South Point Mall" prefers `shop=mall` The Streets at Southpoint over Porsche Southpoint.
4. The best candidate with similarity ≥ 0.5 wins. With none, the result is `place_not_found`.

Focus: the origin for the destination, the current location for the origin, and the midpoint of the trip for `place` stops.

### Aliases

Before all of this, the whole utterance is looked up in a short alias table (`PlaceAliases.table`, one line per entry). Each entry lists
the names to look for, best first; the first one the index has (similarity ≥ 0.8, no variants tried) wins and the match is `fuzzy`.
With none, the words are resolved as spoken. An alias applies only to the whole utterance ("DPAC" yes, "DPAC parking" no).

| Spoken | Looked up as |
|---|---|
| DPAC | Durham Performing Arts Center |
| DBAP | Durham Bulls Athletic Park |
| NCMA | North Carolina Museum of Art |
| RDU, RDU Airport, Raleigh-Durham (International) Airport | Raleigh-Durham International Airport, else RDU Airport at Terminal 1 |
| Crabtree, Crabtree Valley | Crabtree Valley Mall |

The NC index has no airport feature (only its terminal bus stops, parking and hotels), so "RDU" ends at the Terminal 1 stop until
the index gets one. Keep the table short: add a name only when no spelling variant, kind word or prior reaches it.

Misses on the NC index before #185 ("DPAC", "RDU", "RDU Airport terminal 2", "Crabtree") resolve to the Durham Performing Arts
Center, RDU Airport at Terminal 1, RDU Airport at Terminal 2 and Crabtree Valley Mall (`results/m7/LB-064.md`). The card shows the
matched name, so a wrong match is visible.

## Performance

The solve times below are from a release build on the Mac, not the phone; re-measure on the phone. The NC graph (`data/m5`), the
NC search index (`data/m8`), all 60 LB-060 cases, and 5 runs after a warm-up give these per-case medians: median 52 ms, p90 116 ms,
max 218 ms (`results/m7/LB-064.md`). The engine's one-time snap index build (1 s) is not included. The slowest case is vr-024: a
fuzzy name (about 150 ms of searches), 8 engine routes, and 2 along-route searches.

## Charging stops

An `ev_charging` stop is planned like a gas stop: a charger on the way (never one tagged as not for public use), within the safe
share of `fuel_range_mi` when a range is given (`is_fuel` is true for it, and the `fuel_*` / `range_short` conflicts apply). The notes
give the charger's plugs and speed as far as the data has them, and say that the arrival time does not include charging. One stop only:
no planning of several charges along a long trip, no charging time, no preference for fast chargers yet.
