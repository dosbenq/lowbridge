# Corridor stops by category

**Status: v1.0** (PL-6). Given a route and a kind of stop (fuel, food, lodging, rest, attraction, or any stop category), return the
places of that kind within a corridor of the route, **in driving order**, each with where it is along the route and what the detour
costs. Swift only, no UIKit.

There is one implementation. Corridor stops are [search along route](along_route.md) (`AlongRoute.stopsAlongRoute`: same candidate
search in the Overture/OSM index, same detour search on the road graph) asked for a category and listed by distance along the route
instead of by detour. The trip planner (`app/TripPlanner`, which already calls `AlongRoute` for `on_the_way` stops) and typed
search-along-route use the same code; nothing is copied.

## API (package `app/AlongRoute`, `LowbridgeAlongRoute`)

```swift
let finder = AlongRoute(engine: engine, index: searchIndex)
let r = try finder.corridorStops(
    route: route,                // route.md response route, with edge_ids
    category: "food",            // a group id (below), a stop category id ("pharmacy"), or a phrase ("gas station", "rest stop")
    n: 10, maxDetourMin: 10,     // best n by detour within maxDetourMin, then listed along the route
    request: req,                // the RouteRequest the route was made with
    alongRangeM: nil,            // optional window of the route (remaining route, one leg)
    corridorM: nil, cancel: nil)
r.stops                          // [AlongRouteStop], ascending distance_along_route_m
```

Each `AlongRouteStop` is as in along_route.md: `name`, `category` / `categoryLabel`, `brand`, `lat`, `lon`, `distance_along_route_m`
(where the detour leaves the route; from the route start, or the start of `alongRangeM`), `rejoin_along_route_m`,
`distance_from_route_m`, `detour_real_min` (the detour estimate to show), `detour_min` (the search cost), `on_route`, `detourLabel`.
The corridor is `corridorM` (default 5 m per second of `maxDetourMin`, 500 m to 6 km) and the detour limit is `maxDetourMin`;
a stop must pass both.

Order: `distance_along_route_m` ascending, then `detour_min`, then id. Which stops are returned is the same as
`stopsAlongRoute` with the same arguments (the best `n` by detour); only the order differs. `stopsAlongRoute` has a new last
parameter `order: StopOrder = .detour` (`.alongRoute` gives driving order); the default is the behaviour before PL-6.

Errors: `SearchError.invalidQuery` for an unknown category, `n` not 1...50 or `maxDetourMin` not 0...60; `RouteError` as in along_route.md.

## Groups

`CorridorGroup.all` maps the planner's kinds to stop categories (`StopCategories`, search.md). `CorridorGroup.resolve(_:)` takes a
group id, else a single category id or phrase.

| Group | Stop categories | Matches |
|---|---|---|
| `fuel` | `fuel` | `amenity=fuel`, Overture gas stations |
| `ev_charging` | `ev_charging` | `amenity=charging_station` |
| `food` | `restaurant`, `coffee` | restaurants, fast food, food courts, cafes |
| `lodging` | `hotel` | `tourism` hotel, motel, guest_house |
| `rest` | `restroom`, `rest_area` | `amenity=toilets`, `tourism=picnic_site` |
| `attraction` | `attraction` | `tourism` attraction, museum, viewpoint, zoo, theme_park, aquarium, gallery |

A group of several categories searches each, merges the places (a place once) and keeps the best `n` overall.

`rest_area` and `attraction` are new search-only categories in `StopCategories.travel` (like the food kinds in `StopCategories.food`):
`StopCategories.resolve` and `category(id:)` know them, so typed search finds "museum" and "rest stop" too, but they are **not** in
`StopCategories.all`, so the trip request's closed category list ([trip_request.md](trip_request.md)) is unchanged.

## Limits

- **Parks are not a category.** The index keeps OSM `amenity`, `shop`, `cuisine`, `brand` and `tourism` only (search.md); `leisure=park`
  and Overture parks / outdoor places are not in `poi_tag`, so they cannot be found by category. Adding them needs an index change
  (builder and `merge_overture.py`), not done in PL-6.
- Overture places reach a category only through the mapping in `scripts/lb084/merge_overture.py` (stop and food categories and
  hotels); that mapping has no attraction or rest-area entries, so those two categories find OSM places until it is extended.
- The package uses the system SQLite (via `LowbridgeSearch`), so it builds on Apple platforms only (CI job `swift`); no new package.
