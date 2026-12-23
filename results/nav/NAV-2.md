# NAV-2: alternatives, live traffic and traffic reroute on routes planned from graph cells

Date: 2026-12-22. Branch `story/NAV-2`. Interface notes: `docs/interfaces/traffic.md` ("On a route planned from graph cells").
**Load warning:** every timing below was taken while the Mac ran at load average 400 to 950 with many other agents building, so times are
upper bounds, not benchmarks. Counts (alternatives, savings, reroutes) do not depend on load.

## What changed

| Piece | Where |
|---|---|
| Routing on the loaded cell graph (`routeLoaded`, names the engine its edge ids belong to) and the wider join for alternatives (`routeWithAlternatives`, `commitWide`) | `engine/.../Cells/CellRouterLoaded.swift` |
| Rest-of-route costing under an overlay (`Engine.remaining`) and moving an overlay between two joins by (way, source node, target node) (`Engine.translate`) | `engine/.../RouteEval.swift` |
| Synthetic flow tiles (made-up jam / closure written as real MVT) | `engine/.../SyntheticFlow.swift` |
| Alternative rules for long routes (`Engine.alternativeRules`) | `engine/.../Alternatives.swift` |
| Reroute policy (`TrafficRerouter`), fixture served through the real tile client (`FixtureTraffic`) | `app/Guidance/.../TrafficRerouter.swift`, `FixtureTraffic.swift` |
| App: alternatives and live traffic after a cell route, traffic reroute loop, banner and spoken prompt | `Routing.swift` (small), `CellDirections+Loaded.swift`, `LiveTrafficSettings.swift`, `RoutePanel.swift` |

## Alternatives on cell routes (Mac, `lowbridge-cells nav2`, US cells, config `auto,end4,pop30`)

The shown route's own cells hold few other roads, so alternatives come from a wider join: the route's local cells plus the `mid` cells (roads up
to secondary) of the trip's box, joined into a second graph that guidance then follows (edge ids change; the overlay is translated).

| Trip | km | typical min | alternatives on the route's own cells | alternatives on the wider join (default rules before) | after the long-route rules |
|---|---|---|---|---|---|
| Durham to Raleigh | 39 | 28.9 | 2 (+3.8, +7.1 min) | 2 (same) | 2 (same) |
| Chicago to Milwaukee | 148 | 90.5 | 0 | 0 | 2 (+3.3, +24.2 min) |
| Seattle to Portland | 280 | 166.7 | 0 | 0 | 1 at best (sweep, below) |

The strict rule (every stretch where an alternative leaves the best route must take under 1.3 times the best route's time there) found nothing on
the two long trips. Sweep of the rule on the wider join (alternatives found; extra minutes):

| Rules | Chicago to Milwaukee | Seattle to Portland |
|---|---|---|
| default (1.3 detour stretch) | 0 | 0 |
| detour stretch 1.6 on routes over 30 min | 2 (+3.3, +24.2) | 0 |
| 1.6 and shared share up to 0.85 | 2 (same) | 1 (+8.8) |
| 2.0, penalty 2.0 | 0 | 0 |
| 2.0, penalty 2.0, total stretch 1.5 | 3 (+33.0, +42.7, +45.2) | 0 |

Chosen defaults: detour stretch 1.6 and shared share 0.85 for routes over 30 minutes (`AlternativeRules`; short routes unchanged). This also changes
region-graph alternatives on long routes. Seattle to Portland is essentially one corridor (I-5): one alternative at best. The "up to 3 alternatives"
bar is met for Durham to Raleigh (2) and Chicago to Milwaukee (2), **not** for Seattle to Portland (1 expected; the last run of the final rules was not repeated, see not done).
Wider join cost (Chicago to Milwaukee): 3 mid cells, 4.1 MB extra, 671,890 nodes and 1,630,618 edges, join 8 to 21 s, route plus alternatives 15 to 40 s under load.

## Live traffic and closure on a cell route (synthetic flow tiles through the real matcher)

Jam of 30% free flow over 15 km from a third of the way, and a 1.5 km closure two thirds of the way; same route, cells as above.

| Trip | jam edges matched | old route under jam | best route under jam | saving | route changed | closure: closed edges on old route | route avoids it |
|---|---|---|---|---|---|---|---|
| Durham to Raleigh | 48 | 50.1 min | 32.6 min | 17.6 min | yes | 2 | yes (32.6 min) |
| Chicago to Milwaukee | 32 | 113.6 min | 92.3 min | 21.4 min | yes | 3 | yes (92.9 min) |
| Seattle to Portland | 71 | 193.6 min | 182.4 min | 11.2 min | yes | 6 | yes (173.0 min) |

Matching 32 to 71 edges took 6 to 43 ms. `Engine.remaining` agrees with `route.duration_s` to under 0.001 s on the Chicago route (5432.821 against 5432.822 s) and is linear along it (unit test on Durham, 20% bound).

## Traffic reroute during the drive (LB-200)

Policy: refresh the flow tiles ahead every 180 s (`-trafficRefresh`), reroute when the best route from the car saves over 120 s (`-trafficMinSaving`) or
the route ahead uses a closed edge the new one avoids; no reroute within 300 s of the last. Both routes are costed by the same engine under the same overlay.

- Replayed Durham drive (`TrafficRerouterTests`, RouteSimulator, synthetic tiles): a closure appearing at 30 s gives exactly one reroute, at the first refresh after it appears, and the new route avoids it; a 90% slowdown over 40% of the trip gives exactly one reroute; no condition gives none.
- Request budget: one refresh fetches the corridor of the next 40 min (14 tiles on Chicago to Milwaukee, zoom 12). At the default 180 s that is about 280 tile requests per hour of driving on that corridor (14 tiles x 20 refreshes) if no tile is served from memory; the 60 s max-age of TomTom's tiles means every refresh fetches. The fixture's own refresh (15 s) logged 3,300 tiles/h; that is the test setting, not the default.

## iPhone simulator (iPhone 17, own device, voice muted, no TomTom key, no TomTom call)

Chicago to Milwaukee from cells, fixture traffic, `-trafficRefresh 15 -simDrive 1 -simSpeed 8`; cold cell cache: route in 15.6 to 22.7 s (14 local + 1 highway cell, 26.8 MB), live traffic applied (14 tiles, +0.7 s), alternatives from the wider join (2 found, +6.5 to 12 s).

| Run | Fixture | What the app did |
|---|---|---|
| A | `jam=30:60:35` (+ a closure at km 90 that the detour never reached) | first refresh: the driven route had a 2,087 s delay, the best route from the car saved 1,643 to 2,051 s: one reroute, banner "Traffic ahead. Taking a faster route, saving 27 minutes."; later checks `old == new`, stay; the drive then ran to "You have arrived" in Milwaukee |
| B | `closure=40:41.5:30` (closure appears 30 s into the drive) | the check at 3.8 km saw 7 closed edges ahead on the driven route; the best route avoided them and was 35 s longer: one reroute, banner "A road ahead is closed. Taking another route." (`closure: true`) |

Screenshots: `results/nav/NAV-2-alternatives.png`, `results/nav/NAV-2-closure-reroute.png`, `results/nav/NAV-2-before-closure.png` (the location-permission sheet of the simulator covers part of them; `simctl privacy grant` did not suppress it). Each run's log shows exactly one `TRAFFIC_REROUTE`.

## Tests after the final rebase (build.sh, load present, timings not used)

- Engine: `Nav2Tests`, `AlternativesTests`, `TrafficTests`: 15 tests, 0 failures. The long-route alternative rules (`longLocalStretch`, `longMaxShare`) apply only to routes over 30 min, which no committed fixture has; they are covered by the Chicago to Milwaukee and Durham to Raleigh measurements above and, for short routes staying unchanged, by `AlternativesTests`.
- Guidance: `TrafficRerouterTests`, `FixtureTrafficTests`, `LiveTrafficTests` and `StopNumberingTests`: 13 tests, 0 failures.
- App: `xcodebuild -scheme Lowbridge` for the simulator, BUILD SUCCEEDED.

## Found while testing (fixed)

An early version adopted the wider graph while the app was already navigating a route of the narrower graph (edge ids of two graphs mixed); the log showed the remaining-time estimate
collapsing to 0. Now the wider join is only committed (`commitWide`) when guidance switches to it in one synchronous step, `routeLoaded` takes the engine the caller's edge ids belong to and refuses others, and a request that has to join again carries no overlay.

## Not done

- Driving history is still keyed to the region graph (`DrivingHistoryStore.observe` is skipped on cell routes). #295 (learned factors by stable edge key) is not started; `Engine.translate` is the lookup it needs for the in-memory overlay only.
- Incident feeds (TomTom incidents) are not used: closures come from flow tiles' `road_closure` only. No incident or closure drawn on the map (US-21).
- Reroute on traffic only on the loaded cell graph: a faster route that needs cells not loaded is not taken (no fetch during a traffic check).
- Real TomTom was not called (NAV-3 owns the budget); ETA accuracy against TomTom on US routes is not measured. Everything above uses synthetic tiles.
- Times were measured under heavy load. The wider join's memory on an iPhone was not measured (the simulator runs on the Mac); a device run is needed before relying on it for long trips.
- Spot check of guidance warnings and horizon on 10 cell routes (US-12) not done beyond the Chicago drives.
- Seattle to Portland was not re-run with the final rules (shared share 0.85 gave 1 alternative in the sweep).
