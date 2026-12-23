# NAV-22 (US-31, refs #216): home and route-choice screen: WORK IN PROGRESS (paused)

## Built so far
- `engine/.../RouteChoice.swift` (+ `RouteChoiceTests`, 8 tests pass): per-route facts, tags (Fastest from the minimum duration, Tolls/No tolls only when the engine reports tolls, highway share from the route's own graph edges, Fewer turns only when strictly fewer, vehicle fit only for non-car profiles), the plain "why slower/faster" sentence (measured differences only, no traffic claim without live traffic), and the arrive-by solver (at most 3 requests; unit test with an hour-dependent duration converges).
- App: `TripTiming.swift` (leave now / depart at / arrive by, launch args `-departAt`, `-arriveBy`; lock-guarded `DepartureOverride` read by `RouteService`, never set while navigating), `RouteModel+Timing.swift` (arrive-by refine, facts cache, fit-all-routes camera with measured panel height), `RouteChoiceViews.swift` (depart button and sheet, avoid chips, route cards, tag chips, why sentence). Thin hooks in Routing.swift, RoutePanel.swift, RouteService.swift, RouteModel+Alternatives.swift, MapView.swift, UITestHooks.swift.
- Simulator evidence so far (NC graph, Debug build): Durham to Raleigh shows three route cards, tags, the sentence, all routes inside the free map area: `img/NAV-22-durham-raleigh.png`.
- UI tests (`RouteChoiceUITests`): depart-at, arrive-by, avoid-highways chip pass on the Durham fixture. The alternatives test fails: the Durham fixture pair used returned only 1 route (routes=1, preview=fits); a different pair is being tried.

## Where I stopped / next steps
1. Find a Durham-fixture pair with 2+ routes (last tried 36.0520,-78.9700 to 35.9500,-78.8500, not yet run), re-run `RouteChoiceUITests`.
2. Chicago to Milwaukee from cells with alternatives (needs network): screenshot, plus a cells UI test.
3. Screenshot of depart-at and arrive-by sheets; "Leave by" note.
4. Rebase on origin/main (NAV-3 / PR 350 also sets `departure_time` in RouteService.swift: keep both lines, mine only overrides when a time is chosen), full UI suite and app build after the rebase.
5. The shared derived-data folder failed once on a missing MapLibre artifact (a path under another story's scratch folder): rebuild may need a package resolve.
6. Delete simulator "Lowbridge NAV-22" at the end.

## Not verified yet
Hour-dependent ETA (needs NAV-3 merged); "avoid unpaved" has no engine option; canvas match, Home/Work/recents untouched; nothing run on a device.
