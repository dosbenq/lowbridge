# Stops along a route

**Status: v1.1** (LB-063; v1.1 = #179 real minutes, #178 junction-aware candidates; additive, nothing renamed). Finds the best places of a kind (a stop category such as `coffee`, a brand such as "Starbucks", or any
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
`detour_min` (added minutes as the search costs them, 0.1 resolution: the ranking key), `detour_real_min` (real added clock minutes,
0.1 resolution: **show this one**, see "Detour minutes"), `distance_along_route_m` (where the detour leaves the route),
`rejoin_along_route_m`, `distance_from_route_m` (straight line to the route line), `on_route`, and `detourLabel`
("+4 min" from `detour_real_min`, or "on route" when it costs nothing). Distances along the route are measured from the route start, or from the start
of `alongRangeM` when given. `AlongRouteResult` also carries `candidates` (places sent to the detour search), `reachable`, and
timings. Errors: `SearchError.invalidQuery` (`n` not 1...50, `maxDetourMin` not 0...60) and `RouteError` (`cancelled`,
`invalid_request` when the route has no `edge_ids`).

For a leg of a trip (#114): route the leg (`origin -> next stop`), call `stopsAlongRoute` with that route and the trip's
`RouteRequest` (vehicle, avoid, departure time of the leg). A route with waypoints has the edge ids of all its legs, so
`alongRangeM` can select one leg by its distances (`legs[i].distance_m`).

`stopsAlongRoute` takes a last parameter `order: StopOrder = .detour`; `.alongRoute` lists the same best `n` in driving order. That is
how corridor stops are built, see [corridor_stops.md](corridor_stops.md) (PL-6); the default ranking below is unchanged.

Order: `detour_min` (the search cost) ascending, then where the detour leaves the route (earlier first), then id. The list is deterministic.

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

With `request.options.intersection_costs: true` (LB-094) "time" also includes the turn costs, signal and stop delays and urban slowdown of
the route model ([costs.md](costs.md)): the route's own turns are part of its time and the detour pays the turns where it leaves the
route, at its own junctions and where it rejoins. Before LB-094 the detour search ignored turn costs, so a stop read 6 to 30 s where
the re-route was 30 to 64 s. Now it is within 10% of the re-route (the tests compare on Durham). Pass the request the route was made
with, or the detour is timed without them.

**Real minutes (v1.1).** `detour_real_min` is the added clock time of the same detour path: the path that won the search (leave node A,
stop, rejoin node B) timed edge by edge with the travel times (learned or speed-limit, as the request says) and without any avoid penalty,
minus the real time of the route between the same nodes (never below 0). It is never above `detour_min` and equals it when no avoid
option is on. Example: a stop on a toll spur that adds 2 minutes of driving costs `detour_min` 22 when the request has `avoid_tolls`
(each toll edge costs 10x its time plus a minute) and `detour_real_min` 2; the app shows "+2 min". Ranking, `maxDetourMin` and the
detour prune still use `detour_min`: a stop over an avoided road ranks lower, and a stop whose penalised cost is over the limit is not
returned however short the drive. The engine call has the same pair: `Detour.detour_s` (cost) and `Detour.detour_real_s` (clock).
The trip solver (#114) shows `detour_real_min` and may rank by either.

The vehicle filter applies: edges closed to the vehicle are not used to leave, reach or rejoin, and destination-only roads stay
open at the stop's own road and the route's ends, as in `route`. Turn restrictions hold at the node where the detour leaves the
route and where it rejoins it, except at the very start of the route and for a stop within 1 m of a junction, which may be entered
and left over any edge there (the same as `route` seeds its own ends).

## Algorithm

1. **Candidates** (`LowbridgeAlongRoute`). The route line is cut into chunks of about 4 km. For each chunk, one
   `SearchIndex.places(matching:)` query (search.md "All places in a box") with the chunk's bounding box padded by the corridor, `kinds: [poi]`,
   and the category or the text. Places are de-duplicated, measured against the line (planar metres, nearest point and its distance
   along the route) and kept within `corridorM` (default 5 m per second of `maxDetourMin`, 500 m to 6 km: a stop 3 km from the
   route cannot be a 2 minute detour). The 100 nearest to the line go on (`AlongRoute.maxCandidates`), and since v1.1 (#178) also, up to 160 in all
   (`maxTotal`): the 6 nearest of every 4 km stretch of the route (`perBucket`), so a long route keeps candidates in every stretch,
   and the 3 nearest to each route maneuver (turn, exit, ramp, merge) among the places not yet chosen (`perJunction`), so a place
   on the crossing road at an exit is not lost to a dense stretch. Nearest-first by straight line alone dropped such places in dense
   categories (restaurants), and the cap bounds the time (about 0.5 ms per candidate). `AlongRoute.junctionAwareCandidates = false`
   restores the plain nearest 100 (kept for comparisons).
2. **Detours** (`Engine.detours`, `Detours.swift`). Two searches serve every candidate. A forward search starts from every route
   edge at the time the route reaches its end; a backward search starts from every route edge at the time left after its start.
   `F(P)` is the cheapest way from the start through any route node to P, `B(P)` the cheapest way from P through any route
   node to the end; `detour(P) = F(P) + B(P) - route time`. Seeds are edges, so turn bans hold where the path leaves or joins the
   route. P is snapped to its nearest road (500 m at most) and may be reached over, and left over, either direction of that road.
   With intersection costs the searches run on edge states (an arrival over an edge) and pay every turn, as the route search does.
   Each search stops expanding a branch after `maxDetourMin` of time spent off the route, and ends when every point it can reach has
   its final cost. That limit is a prune: a place reachable only by a long way round (for example along a parallel road) can come back
   with a larger detour than the true one or not at all. A point on the route has detour 0.
3. **Rank** by `detour_min`, return `n` within `maxDetourMin`.

`Engine.detours(route:points:request:maxDetourS:alongRangeM:cancel:)` is public for callers with their own points: it returns one
`Detour?` per point (`detour_s`, `leave_along_m`, `rejoin_along_m`, snapped point, `on_route`), nil for a point more than 500 m from a
road, unreachable or over the limit. It takes the engine's request lock like `route`, so calls from several threads run one at a time.

## Performance

v1.1 (#178, #179), same four routes and queries, release build on the Mac (not the phone), machine under load from other jobs: restaurant
(the dense category) goes from 69 to 176 ms median before to 95 to 223 ms now, worst call 294 ms; every other row is within noise of v1.0.
See `results/m7/I-179.md`. v1.0 numbers:

Release build on the Mac (Apple silicon, NC graph and search index, 100 candidates at most), see `results/m7/LB-063.md`: four 34 to 54 km
Triangle routes, N = 5, max detour 10 min, five queries each: medians 6 to 90 ms (coffee and restaurant slowest), worst call 112 ms.
This is the Mac, not the phone; the phone's CPU is slower, so re-measure there. The one-time snap index build of the engine (1.2 to 2.4 s on
this Mac, `Engine.prepare()`) is not part of a call.
