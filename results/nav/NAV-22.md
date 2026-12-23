# NAV-22 (US-31, refs #216): route-choice screen

Depart at / arrive by, per-route tags, a plain sentence on why an alternative is slower or faster, and a route preview that fits every route above the panel and stays in view while choosing.

## What was built
- `engine/swift/LowbridgeEngine/.../RouteChoice.swift`: pure logic with 8 unit tests. Facts per route (duration, distance, motorway share read from the route's own graph edges, turn count, tolls, live-traffic delay, vehicle fit); tags; the sentence; the arrive-by solver.
  - **Tags:** "Fastest" is the smallest `duration_s`, not index 0. "Tolls" / "No tolls" appear only when the engine reports tolls (`tolls == nil` gives no tag). "Fewer turns" only when strictly fewer than another route. Vehicle fit only for non-car profiles and only when a limit was actually found on the route.
  - **Sentence:** only measured differences (tolls, highway share >= 15 points, turns >= 2, distance >= 0.5 mi), three at most; no traffic claim unless the route carries live-traffic delay.
  - **Arrive-by:** the engine has no arrive-by, so the app solves it: departure = arrival minus duration, re-asked at most 3 times until they agree within 2 min. If the answer is in the past it says "Leaving now you arrive ..., N min after ...". Unit test with an hour-dependent duration converges.
- App (new files): `TripTiming.swift`, `RouteModel+Timing.swift`, `RouteChoiceViews.swift`. Departure travels in a lock-guarded holder read by `RouteService`, never set while navigating (reroutes and along-route search leave now). A chosen time in the past is ignored. Live traffic is skipped for a future departure.
- Thin hooks: Routing.swift (4 properties, 2 lines), RoutePanel.swift (the old private card row is replaced by `RouteChoiceBlock`; the details below it now scroll in a 150 pt window so the map keeps the route in view), RouteService.swift (one override line in each of the two request builders, plus `CameraCommand.bottom`), RouteModel+Alternatives.swift (refit when alternatives land), MapView.swift (bottom inset from the measured panel), UITestHooks.swift (status adds `routes=`, `selected=`, `preview=fits|cut`).
- `departure_time` and PR 350: that PR sets `departure_time` = now in the same two builders. Mine only adds a line that overrides when the user chose a time; keep both lines when merging.

## Evidence (Debug build, iPhone 17 simulator, voice muted, no TomTom key)
| Case | Result | Screenshot |
|---|---|---|
| Durham to Raleigh, NC graph (region) | 3 route cards (29 min fastest, +4, +7), tags, sentence, all routes inside the free map area | `img/NAV-22-durham-raleigh.png` |
| Durham fixture, 3 routes | card 1 and 2 selected in turn, `preview=fits` both times (UI test) | `img/NAV-22-alternatives-first.png`, `-second.png` |
| Chicago to Milwaukee, graph cells (network) | 3 alternatives (92 mi / 89 mi / 96 mi); second selected: "3 min slower: avoids the tolls, stays off the highway more and 3.1 mi shorter."; `preview=fits` | `img/NAV-22-chicago-milwaukee-first.png`, `-second.png` |
| Depart at 2030-01-08 09:00 | button reads "Depart <time>", arrival uses that time | `img/NAV-22-depart-at.png` |
| Arrive by 2030-01-08 09:00 | note "Leave by <time> to arrive by <time>" | `img/NAV-22-arrive-by.png` |

`preview=fits` is computed in the app (every route point projected into the map area the panel leaves free), not read from a screenshot. Durham to Raleigh was checked on screenshot only.

## Tests
- Engine: `RouteChoiceTests` 8 pass.
- UI (new): `RouteChoiceUITests` (depart-at, arrive-by, alternatives with tags/sentence/selection/preview, avoid-highways chip) and `CellsRouteChoiceUITests` (Chicago to Milwaukee, needs network). After the final rebase onto origin/main (NAV-1 and the place card merged): full UI suite 19 tests, 0 failures (includes the network cells tests); engine package `swift test` 237 XCTest tests, 0 failures. Debug build, loaded Mac (other agents building).

## Not done / not verified
- **Hour-dependent ETA.** On this base, `departure_time` changes the arrival clock and conditional restrictions only; hour-of-day speeds come with NAV-3 (PR 350). So depart-at and arrive-by were not seen changing a duration in the app; the solver's convergence is proven only by the unit test. Re-check after NAV-3 merges.
- "Avoid unpaved": no engine option, no chip.
- Matching the approved canvas, Home/Work/recents list: not touched; the screen is the existing route panel with the new block, not a redesign.
- Highway share counts motorways and links only (road class 0); trunk roads count as non-highway.
- Vehicle-fit tag with a truck profile: logic unit-tested, not seen in a simulator.
- Starting navigation with a future departure plans nothing special: guidance starts now on the route shown.
- Debug build timings on a loaded Mac (Chicago to Milwaukee: first route 12.8 s, alternatives +6.3 s).
- Nothing on a device.
