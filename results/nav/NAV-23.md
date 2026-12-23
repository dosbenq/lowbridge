# NAV-23: live traffic on the map (US-21) - WORK IN PROGRESS, paused

Status: paused by request; not finished. Nothing below is a final result.

## Done so far (committed on story/NAV-23)
- `app/Guidance/.../TrafficMap.swift`: classes (slow/heavy/stopped/closed), view to zoom-12 tiles (nearest first, max 8, within 12 km), `TrafficMapStore` with the budget rules (min zoom 12, no refetch within 300 s, fetch only when active, 60 s retry, 100 requests per rolling hour, redraw from rerouting's cache with no request, lines kept 10 min), GeoJSON. `LiveTraffic` got `fetch`/`cachedTiles` (small).
- `TrafficMapTests` (10 tests) pass, full Guidance suite passed (235 tests, 0 failures) before the app work.
- Budget measured in a virtual-clock one-hour drive (stub transport, `max-age=60`, 65 mph straight road): rerouting alone 197 requests/h; with the layer, follow camera 194 + 39 = 233; wide 14 km view at z13 191 + 94 = 285; parked with map open 0 after the first pass. Under 400 in all cases; the layer's own cap is 100/h.
- App: `TrafficMapLayer.swift` (layers above the route, `TrafficMapDriver` passes), `TrafficMapControls.swift` (toggle + legend, only with key), `Theme+Traffic.swift`, `TrafficMapFixture.swift` + `-trafficFixture "map=1"`, thin hooks in MapView/LowbridgeApp/RouteModel+TrafficReroute, pbxproj, privacy copy, docs/interfaces/traffic.md section.
- App built once for the simulator (before the last guard change).

## Where I stopped / next steps
1. Last edit (not yet built): the driver's pass runs unless the app is in the background (was "active only"), so it runs under the location prompt. Rebuild with the shared derived-data folder (the shared folder's build graph still points at a removed NAV-21 path: "no XCFramework found" error; needs a clean package state or a rebuild by whoever owns it).
2. Screenshots: Chicago and Durham, light and dark, `-trafficFixture map=1 -camera lat,lon,zoom` via the simulator script; first attempt showed the map and legend but the location prompt blocked passes. Save under `results/nav/img/`.
3. No-key check (no toggle, no layer, no request), full tests, rebase on origin/main, rebuild, finish this doc (including what is not verified: dense real tiles and frame rate, real TomTom data, closure/incident points not in flow tiles, tile-terms question for the 10-minute display), open the PR.
4. Delete my simulator ("Lowbridge NAV-23") and scratch (dd-shared stays shared; nav23-dd removed when done).
