# Stops along a route

**Status: v1.0** (LB-063). Finds the best places of a kind (a stop category such as `coffee`, a brand such as "Starbucks", or any
words) near the current route, ranked by the minutes each would add to the trip. Typed search ("coffee on my route") and the voice
trip solver (#114, one call per stop and leg) use the same API. Swift only, no UIKit: package `app/AlongRoute`
(`LowbridgeAlongRoute`), which depends on `LowbridgeEngine` (the detour search) and `LowbridgeSearch` (the places).

## API

```swift
let finder = AlongRoute(engine: engine, index: searchIndex)          // call from the queue that owns `index`
let r = try finder.stopsAlongRoute(
    route: route,                    // a route.md response route: needs edge_ids (route.md 1.6)
    query: .category("coffee"),      // or .text("starbucks"); StopQuery(words: "coffee") picks whichever fits
    n: 5, maxDetourMin: 10,
    request: req,                    // the RouteRequest the route was made with: vehicle, avoid options, departure_time (default: a car)
    alongRangeM: from...to,          // optional: only this part of the route counts (remaining route, or one leg)
    corridorM: nil, cancel: nil)
r.stops[0]    // AlongRouteStop
```

`AlongRouteStop`: `name`, `osm`, `id`, `category` / `categoryLabel` (nil for a text query on a place in none), `brand`, `lat`, `lon`,
`detour_min` (added minutes, 0.1 resolution), `distance_along_route_m` (where the detour leaves the route),
`rejoin_along_route_m`, `distance_from_route_m` (straight line to the route line), `on_route`, and `detourLabel`
("+4 min", or "on route" when it costs nothing). Distances along the route are measured from the route start, or from the start
of `alongRangeM` when given. `AlongRouteResult` also carries `candidates` (places sent to the detour search), `reachable`, and
timings. Errors: `SearchError.invalidQuery` (`n` not 1...50, `maxDetourMin` not 0...60) and `RouteError` (`cancelled`,
`invalid_request` when the route has no `edge_ids`).

For a leg of a trip (#114): route the leg (`origin -> next stop`), call `stopsAlongRoute` with that route and the trip's
`RouteRequest` (vehicle, avoid, departure time of the leg). A route with waypoints has the edge ids of all its legs, so
`alongRangeM` can select one leg by its distances (`legs[i].distance_m`).

Order: detour minutes ascending, then where the detour leaves the route (earlier first), then id. The list is deterministic.

### Typed phrases

`AlongRouteQuery.parse(_:)` reads "coffee on my route", "gas station along the way", "along my route starbucks", "pharmacy en
route": one of the phrases `on/along my/the route`, `on/along my/the way`, `on/along route`, `en route` at the start or the
end of the text (whole words), and what is left. The rest is a category when `StopCategories.resolve` knows it, else text (a
brand or name). It returns nil without such a phrase (so "coffee" is an ordinary search) and for a phrase alone. The app
(`SearchBar`) uses it when a route exists: results are the 5 best stops within 10 min as "+N min · Coffee · 2.3 mi ahead"; picking
one adds it to the trip as a stop. While navigating, only the route ahead of the car counts.

## Detour minutes

`detour = time(start -> A -> P -> B -> end) - time(start -> end)`, minimised over route nodes A (where the driver leaves the
route) and B (where they rejoin it; B may be before A, which is then a loop). When the route is a shortest path this equals
`route(waypoints: [P])` minus the route's time, with the same vehicle, options and departure time: the tests check that against
the engine's own re-route, on a grid fixture (also with turn bans) and on the Durham graph. "Time" is the search cost: the
learned cost model when the request uses it, speed limits otherwise, and `avoid_*` penalties count (a detour over a road the driver
asked to avoid costs the penalty), so with avoid options `detour_min` can be larger than the clock time.

The vehicle filter applies: edges closed to the vehicle are not used to leave, reach or rejoin, and destination-only roads stay
open at the stop's own road and the route's ends, as in `route`. Turn restrictions hold at the node where the detour leaves the
route and where it rejoins it, except at the very start of the route and for a stop within 1 m of a junction, which may be entered
and left over any edge there (the same as `route` seeds its own ends).

## Algorithm

1. **Candidates** (`LowbridgeAlongRoute`). The route line is cut into chunks of about 4 km. For each chunk, one
   `SearchIndex.places(matching:)` query (search.md "All places in a box") with the chunk's bounding box padded by the corridor, `kinds: [poi]`,
   and the category or the text. Places are de-duplicated, measured against the line (planar metres, nearest point and its distance
   along the route) and kept within `corridorM` (default 5 m per second of `maxDetourMin`, 500 m to 6 km: a stop 3 km from the
   route cannot be a 2 minute detour). The 100 nearest to the line go on (`AlongRoute.maxCandidates`): a cap that bounds the
   time in dense categories (restaurants) and can miss a farther place that happens to sit at a junction.
2. **Detours** (`Engine.detours`, `Detours.swift`). Two searches serve every candidate. A forward search starts from every route
   edge at the time the route reaches its end; a backward search starts from every route edge at the time left after its start.
   `F(P)` is the cheapest way from the start through any route node to P, `B(P)` the cheapest way from P through any route
   node to the end; `detour(P) = F(P) + B(P) - route time`. Seeds are edges, so turn bans hold where the path leaves or joins the
   route. P is snapped to its nearest road (500 m at most) and may be reached over, and left over, either direction of that road.
   Each search stops expanding a branch after `maxDetourMin` of time spent off the route, and ends when every point it can reach has
   its final cost. That limit is a prune: a place reachable only by a long way round (for example along a parallel road) can come back
   with a larger detour than the true one or not at all. A point on the route has detour 0.
3. **Rank** by `detour_min`, return `n` within `maxDetourMin`.

`Engine.detours(route:points:request:maxDetourS:alongRangeM:cancel:)` is public for callers with their own points: it returns one
`Detour?` per point (`detour_s`, `leave_along_m`, `rejoin_along_m`, snapped point, `on_route`), nil for a point more than 500 m from a
road, unreachable or over the limit. It takes the engine's request lock like `route`, so calls from several threads run one at a time.

## Performance

Release build on the Mac (Apple silicon, NC graph and search index, 100 candidates at most), see `results/m7/LB-063.md`: four 34 to 54 km
Triangle routes, N = 5, max detour 10 min, five queries each: medians 6 to 90 ms (coffee and restaurant slowest), worst call 112 ms.
This is the Mac, not the phone; the phone's CPU is slower, so re-measure there. The one-time snap index build of the engine (1.2 to 2.4 s on
this Mac, `Engine.prepare()`) is not part of a call.
