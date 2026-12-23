# NAV-23: live traffic on the map (US-21)

Branch `story/NAV-23`. The map draws slowed roads and closures from the TomTom Orbis flow tiles rerouting already uses, with the owner's own key.
Interface notes: `docs/interfaces/traffic.md`, "Traffic on the map".

## What it does
- One source: `TrafficFeed.live` (the reroute tile client), so one in-memory cache bounded by Cache-Control. Decoded with the engine's `MVT.flowPieces`, drawn from an `MLNShapeSource`, never from a MapLibre vector source (no on-disk cache, key stays in a header).
- Drawn: slow (45 to 70% of free flow), heavy (20 to 45%), stopped (under 20%), closed (`road_closure`: dark, dashed). Free flow is not drawn (green is reserved for road signs). One line per direction, offset right of travel. Widths differ by class and the legend names each class in words. Layer sits above the route and under the maneuver arrow and labels; light and dark use Theme tokens (`Theme+Traffic.swift`).
- Toggle and legend (with "Updated hh:mm" and "Traffic © TomTom") in the top-right map controls. **No key, or "Use live traffic" off: no toggle, no legend, no layer, no request** (checked on the simulator: screenshot and 0 `TRAFFIC_MAP` log lines, `img/NAV-23-nokey.jpg`). The key is re-read when About closes.
- Incidents: the flow tiles carry closures (`road_closure`) but no incident points, so there are no incident icons. Work zones and a separate incidents feed are not done.

## Request budget
Rules (all in `TrafficMapStore`, unit-tested): layer from map zoom 12 only; at most 8 zoom-12 tiles per pass, nearest the view centre and within 12 km of it (a tilted follow camera sees far); a tile is not asked for again within 5 minutes; requests only while something moved (a finger on the map, or the map centre or the car moved 100 m since the last pass), so a parked phone sends nothing; none while the app is in the background; a failed tile waits 60 s; at most 100 of the layer's own requests in any rolling hour; right after each rerouting refresh the layer redraws the tiles in view from the cache with no request; a style reload redraws from memory.

Measured in `TrafficMapTests.testRequestsPerDrivingHourWithTheMapLayerOn`: a virtual one-hour drive at 29 m/s on a 130 km straight road, reroute loop every 180 s over the engine's own `corridorTiles`, stub transport answering `max-age=60` (as TomTom does), the map taking a pass every 10 s.

| Case | Rerouting requests/h | Map layer requests/h | Total |
|---|---|---|---|
| Rerouting alone | 197 | n/a | 197 |
| Layer on, follow camera (2.5 km around the car, z15) | 194 | 39 | 233 |
| Layer on, wide view (14 km around the car, z13) | 191 | 94 | 285 |
| Layer on, parked with the map open for an hour | 200 | 0 after the first pass | 200 |

PR 346's 280/h figure (Chicago to Milwaukee) plus the 100/h cap is 380, under 400. A one-hour simulator run was not done: the fixture's `max-age=10` and `-simSpeed` would distort it.

## Screenshots (fixture traffic, simulator, no TomTom call)
`-trafficFixture "map=1" -camera lat,lon,13.6`: made-up flow on the roads in view (read from the map's own road layers; arterials jam in clusters, side streets rarely), served through the real tile client, decoder, store and layer.
`img/NAV-23-chi-light.jpg`, `NAV-23-chi-dark.jpg` (Chicago Loop), `NAV-23-dur-light.jpg`, `NAV-23-dur-dark.jpg` (Durham). The closed street is not visible in these four views (the fixture marks one near the centre; it was not checked in each shot). The drawn amounts are invented, not a picture of real traffic.

## TomTom calls
None. Everything used the fixture. (Budget for this story: 0 of the allowance.)

## Open question: caching
TomTom tiles carry `max-age=60`. Rerouting drops them at 60 s. The map layer keeps the decoded lines of a tile on screen up to 10 minutes after its fetch (shown as "Updated"), then drops them; a refresh every minute would triple the requests. Nothing is written to disk. `docs/interfaces/traffic.md` says not to persist decoded pieces until the terms question (LB-196) is settled; this is memory only but longer than max-age. Aditya to decide: keep 10 min, or set `TrafficMapPolicy.display_s` to 60 and `refresh_s` to 60 (about 4 to 5 times the map's requests: 8 tiles x 60/h, over budget) or accept an empty map between refreshes.

## Not verified
- Real TomTom data on the map: never fetched. Dense real tiles (16 to 70 KB, thousands of pieces) are unmeasured for decode time and frame rate; the fixture is made up and denser in places (about 300 to 700 lines in view) than a real city's slowed set may be.
- Frame rate and pinch stalls with the layer on (WW-0 gate) not measured.
- A drive with live reroute and the layer together on the simulator was not run (only the budget simulation). The reroute-tick redraw hook (`routeTilesRefreshed`) is covered by a unit test of the store, not seen in the app.
- Route-based fixture (`jam=`, `closure=`) rendering on the map not screenshotted.
- Toggle off / key removal clearing the layer: logic reviewed, not exercised in the UI. The legend's closed swatch dashes and Dynamic Type were not checked.
- iPhone not used; simulator only. Load was heavy on the Mac throughout (builds queued behind other agents).
