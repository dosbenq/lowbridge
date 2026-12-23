# NAV-23b: rerouting obeys the tiles' max-age

Branch `story/NAV-23b`, after NAV-23 (the map layer, PR 360). Decision: TomTom's terms allow keeping a result only within its Cache-Control `max-age` (60 s), so rerouting must not keep the matched overlay or the arrival-time delay longer, and must refresh to match.
Interface notes: `docs/interfaces/traffic.md`, "Rerouting follows max-age (NAV-23b)".

## What changed
| Rule | Where |
|---|---|
| Refresh every **50 s** (was 180 s) while navigating | `TrafficRerouteConfig.refresh_s` (`-trafficRefresh` still overrides) |
| Fetch only with an active route and the car moving (30 m along the route in the last minute) | `TrafficRefreshGate` (`TrafficExpiry.swift`), used by the loop in `RouteModel+TrafficReroute.swift` |
| The overlay is sent only before its tiles' max-age ends; after it, typical speeds | `LiveTraffic.overlay(for:)` returns `expires`; `RouteModel.trafficExpires`; `TrafficExpiry.current` (used by `currentTraffic` and the alternatives request) |
| The ETA delay ends with it | `TrafficDelay(expiresAt:)`: 0 from then on; no delay at all if already expired |
| Tiles the map layer has are shared; everything counts in the one monthly `TrafficQuota` | `LiveTraffic.reuse_s` = 8 s: a cached tile is reused only if fetched less than 8 s ago, so an overlay always has 52 s of life when the next refresh (50 s) comes. Quota counting is in `LiveTraffic.fetch`, unchanged: rerouting stops at 95% of 200,000, the map at 85%. |
| A refresh that gets no data is a miss: typical speeds, nothing decided; two fresh refreshes in a row before a saving can change the route | `TrafficRerouter.missed`, `confirmAfterMiss = 2` (a closure ahead is still taken at once) |

Why 50 s and an 8 s reuse window: a 55 s refresh that reused any cached tile still valid (the first version) fetched only every other refresh and left the overlay expired for about half the time (326 requests/h alone, with gaps). Reusing only very fresh tiles keeps the data continuous at the cost of requests.

## Requests per hour, before and after (stub simulation, not a real drive)
`TrafficMapTests.testRequestsPerDrivingHourWithTheMapLayerOn`: virtual one-hour drive at 29 m/s on a 130 km straight road, rerouting over the engine's own `corridorTiles` (about 10 zoom-12 tiles), stub transport answering `max-age=60`, the map layer taking a pass every 5 s.

| Case | Rerouting | Map layer | Total | Driving hours in the free 200,000 |
|---|---|---|---|---|
| Before (refresh every 180 s) | 197 | n/a | 197 | about 1,000 |
| After, rerouting alone (every 50 s) | 704 | n/a | 704 | about 280 |
| After, with the map layer, follow camera | 704 | 122 | 826 | about 240 (map stops at 170,000 after about 205 h, rerouting at 190,000) |
| After, with the map layer, wide 8-tile view | 704 | 396 | 1,100 | about 180 |
| After, car parked for the hour (map open) | 20 | 0 | 20 | n/a |

Rerouting is about 3.6 times what it was (the 60 s `max-age` forces a refetch of the whole corridor each minute); the map layer costs less than before (122 against 229 in NAV-23's follow case) because its tiles in the corridor are the ones rerouting fetched seconds earlier.

## Tests
- `TrafficExpiryTests`: the overlay is sent only within max-age with its age updated; the ETA delay ends at max-age (and is absent if already expired); `overlay(for:)` reports the expiry; the refresh gate (no history: go; stopped: no; moving again: yes).
- `TrafficRerouterTests`: **hysteresis**: a jam appears, the route changes once, then every other refresh gets no data for the rest of the drive: exactly one reroute (`testARefreshThatGetsNoDataNeverFlipsTheRouteBackAndForth`); after a miss a saving needs two fresh refreshes, a closure does not; the default refresh is inside 60 s.
- `TrafficMapTests`: the budget table above.
- Full Guidance suite: 247 tests, 0 failures before the last small edit to an assertion (the parked-car bound), then the changed test file was rerun alone, see below. Debug and Release builds of the app for the simulator: see below.

## Not verified
- No simulator drive with the fixture: the app wiring (the loop's gate, `trafficExpires` in `currentTraffic`, the ETA hook expiry, the miss path) is covered by compilation and package tests, not seen in the app. Refresh timing in a real drive under load is untested.
- Real TomTom tiles and their real `max-age` (60 s is taken from the interface note); the fixture serves `max-age=10`, so a fixture drive now sends overlays that last 10 s and refresh every 50 s (so it shows traffic a fifth of the time); `-trafficRefresh` can lower that for fixture runs.
- The route shown at plan time (before the drive) keeps the duration computed with traffic until it is planned again; it is a plan-time snapshot, not refreshed or dropped while the user looks at it (no refresh runs when not navigating).
- A car stuck in traffic for a minute (under 30 m) counts as parked: its traffic data runs out and nothing is asked for until it moves 30 m, which is the moment traffic matters most. Chosen to follow the rule as given; a smaller threshold or a speed-based one is a one-line change.
- The monthly allowance counts what this app sent; other uses of the key are not seen.
