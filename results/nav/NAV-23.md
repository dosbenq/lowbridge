# NAV-23: live traffic on the map (US-21)

Branch `story/NAV-23`. The map draws slowed roads and closures from the TomTom Orbis flow tiles rerouting already uses, with the owner's own key.
Interface notes: `docs/interfaces/traffic.md`, "Traffic on the map".

## What it does
- One source: `TrafficFeed.live` (the reroute tile client), so one in-memory cache bounded by Cache-Control. Decoded with the engine's `MVT.flowPieces`, drawn from an `MLNShapeSource`, never from a MapLibre vector source (no on-disk cache, key stays in a header).
- Drawn: slow (45 to 70% of free flow), heavy (20 to 45%), stopped (under 20%), closed (`road_closure`: dark, dashed). Free flow is not drawn (green is reserved for road signs). One line per direction, offset right of travel. Widths differ by class and the legend names each class in words. Layer sits above the route and under the maneuver arrow and labels; light and dark use Theme tokens (`Theme+Traffic.swift`).
- Toggle and legend (with "Updated hh:mm" and "Traffic © TomTom") in the top-right map controls. **No key, or "Use live traffic" off: no toggle, no legend, no layer, no request** (checked on the simulator: screenshot and 0 `TRAFFIC_MAP` log lines, `img/NAV-23-nokey.jpg`). The key is re-read when About closes.
- Incidents: the flow tiles carry closures (`road_closure`) but no incident points, so there are no incident icons. Work zones and a separate incidents feed are not done.

## Caching and request budget (revised: TomTom allows keeping a result only within its Cache-Control max-age)
- Each tile's decoded lines are dropped from memory and from the map at that tile's own expiry (60 s from TomTom), never kept longer. A tile is requested again 7 s before it expires (`renew`, bypassing the shared cache entry, which is replaced), so the visible map does not go empty while it is in use. If a refresh fails, the old lines run out at their expiry and the map hides them; a tile that comes back without a max-age is not kept at all.
- Rules (`TrafficMapStore`, unit-tested): from map zoom 12 only; at most 8 zoom-12 tiles per pass, nearest the view centre and within 12 km of it; each tile about once a minute (about 65 an hour); requests only while the car is moving (GPS speed 0.8 m/s or more, or the map centre or position moved 8 m in 5 s) or the driver touched the map in the last 2 minutes; none with the layer off, no key, or the app in the background; a failed (or not keepable) tile waits 30 s; at most 600 of the layer's own requests in any rolling hour (8 tiles x 60/h is 480); redraw from rerouting's tiles with no request right after each rerouting refresh.
- Monthly allowance: `TrafficQuota` counts every tile request (rerouting and map) per UTC month across launches (a month label and a number in UserDefaults, no tile data). The map stops at 85% of 200,000 (170,000), rerouting at 95% (190,000). It cannot see other apps or devices using the same key.
- Cost of a parked or untouched phone: nothing; its lines disappear 60 s after the last fetch (UX effect: a map left untouched for about 2 minutes loses its traffic until touched).

Measured in `TrafficMapTests.testRequestsPerDrivingHourWithTheMapLayerOn`: a virtual one-hour drive at 29 m/s on a 130 km straight road, reroute loop over the engine's own `corridorTiles`, stub transport answering `max-age=60`, the map taking a pass every 5 s. (Simulation, not a real drive.)

| Case | Rerouting requests/h | Map layer requests/h | Total |
|---|---|---|---|
| Rerouting alone (refresh every 180 s, as today) | 197 | n/a | 197 |
| Layer on, follow camera (2.5 km around the car, z15) | 168 | 229 | 397 |
| Layer on, wide view (14 km around the car, z13, 8 tiles) | 153 | 548 | 701 |
| Layer on, parked with the map open for an hour | 200 | 0 after the first pass | 200 |

Worst case by design: 8 tiles x 65/h = about 520 map + 280 rerouting (PR 346's figure) is about 800/h, about 250 driving hours a month in the free 200K; the follow view measured 397/h (about 500 driving hours a month) and the wide 8-tile view 701/h (about 285 hours).

## Audit: does rerouting follow max-age today? (no code change)
- The tile client does: `LiveTraffic` keeps a tile only until `Cache-Control: max-age` (60 s), no disk. The loop refreshes every 180 s (`TrafficRerouteConfig.refresh_s`), so each refresh refetches the whole corridor (about 197 to 280 requests/h in the simulation and in NAV-2).
- What it keeps beyond max-age is **derived data**: the matched overlay (`RouteModel.traffic`) is reused by reroutes with "no new fetch" and aged by the engine's staleness rule (full for 10 min, fading to nothing at 30 min), and the arrival-time delay (`TrafficDelay`) is held and faded the same way. Under the strict reading (a result may be kept only within max-age) that is retained for up to 30 minutes, and the route's delay is applied for about 180 s per refresh, not 60 s. The older notes in `docs/interfaces/traffic.md` ("Staleness") describe exactly this.
- To comply: refresh every 60 s while navigating and drop the overlay and the delay at 60 s. Simulation, same drive, refresh every 60 s: **586 requests/h** for rerouting alone (against 197 at 180 s), and 497 + 225 map = **722/h** with the layer on a follow camera (about 275 driving hours a month). Alternative with no extra cost: keep 180 s but discard the overlay 60 s after each fetch, so traffic would apply to routing and ETA about a third of the time. Not changed; decision for Aditya.

## Screenshots (fixture traffic, simulator, no TomTom call)
`-trafficFixture "map=1" -camera lat,lon,13.6`: made-up flow on the roads in view (read from the map's own road layers; arterials jam in clusters, side streets rarely), served through the real tile client, decoder, store and layer.
`img/NAV-23-chi-light.jpg`, `NAV-23-chi-dark.jpg` (Chicago Loop), `NAV-23-dur-light.jpg`, `NAV-23-dur-dark.jpg` (Durham). The closed street is not visible in these four views (the fixture marks one near the centre; it was not checked in each shot). The drawn amounts are invented, not a picture of real traffic.

## TomTom calls
None. Everything used the fixture. The revised budget and the audit come from the stub transport only.

## Not verified
- Simulator check after the revision: with the fixture (max-age 10 s) the layer renewed about every 5 s for 80 s (16 passes) and the lines stayed on the map; the 5-minute no-touch run-out and the quota stop were verified in unit tests only, not in the app.
- Real TomTom data on the map: never fetched; the real `max-age` of 60 s is taken from the interface note (the fixture serves 10 s, so on the simulator a tile refreshes every few seconds). Dense real tiles (16 to 70 KB, thousands of pieces) are unmeasured for decode time and frame rate; the fixture is made up and denser in places (about 300 to 700 lines in view) than a real city's slowed set may be.
- Frame rate and pinch stalls with the layer on (WW-0 gate) not measured.
- A drive with live reroute and the layer together on the simulator was not run (only the budget simulation). The reroute-tick redraw hook (`routeTilesRefreshed`) is covered by a unit test of the store, not seen in the app.
- Route-based fixture (`jam=`, `closure=`) rendering on the map not screenshotted.
- Toggle off / key removal clearing the layer: logic reviewed, not exercised in the UI. The legend's closed swatch dashes and Dynamic Type were not checked.
- iPhone not used; simulator only. Load was heavy on the Mac throughout (builds queued behind other agents).
