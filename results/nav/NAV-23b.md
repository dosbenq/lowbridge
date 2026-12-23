# NAV-23b: rerouting obeys the tiles' max-age

Branch `story/NAV-23b`, after NAV-23 (the map layer, PR 360). Decision: TomTom's terms allow keeping a result only within its Cache-Control `max-age` (60 s), so rerouting must not keep the matched overlay or the arrival-time delay longer, and must refresh to match.
Interface notes: `docs/interfaces/traffic.md`, "Rerouting follows max-age (NAV-23b)".

## What changed
| Rule | Where |
|---|---|
| Refresh every **50 s** (was 180 s) while navigating | `TrafficRerouteConfig.refresh_s` (`-trafficRefresh` still overrides) |
| Fetch while there is an active route, until the car has been still for 10 minutes (under 30 m along the route in 10 min) or has arrived; a jam is not "parked". The map layer treats this state as moving too (`RouteModel.trafficActive`) | `TrafficRefreshGate` (`TrafficExpiry.swift`), used by the loop in `RouteModel+TrafficReroute.swift` |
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
| After, car parked for the hour (map open; refreshes only during its first 10 minutes) | 120 | 0 | 120 | n/a |

Rerouting is about 3.6 times what it was (the 60 s `max-age` forces a refetch of the whole corridor each minute); the map layer costs less than before (122 against 229 in NAV-23's follow case) because its tiles in the corridor are the ones rerouting fetched seconds earlier.

## Tests
- `TrafficExpiryTests`: the overlay is sent only within max-age with its age updated; the ETA delay ends at max-age (and is absent if already expired); `overlay(for:)` reports the expiry; the refresh gate: a stop-and-go jam (free flow, 10 minutes creeping, then stopped 3 and 8 minutes) keeps refreshing, becomes parked only after 10 minutes still, and refreshes again when it moves.
- `TrafficRerouterTests`: **hysteresis**: a jam appears, the route changes once, then every other refresh gets no data for the rest of the drive: exactly one reroute (`testARefreshThatGetsNoDataNeverFlipsTheRouteBackAndForth`); after a miss a saving needs two fresh refreshes, a closure does not; the default refresh is inside 60 s.
- `TrafficMapTests`: the budget table above.
- After the final merge of origin/main: full Guidance suite passes (269 tests, 4 skipped, 0 failures), and the app builds for the iOS simulator in both Debug and Release (generic simulator destination, shared derived data).

## Simulator drive (fixture, one run, Debug build, own simulator)
`-route` Durham to Raleigh (cell route, 39 km), `-navigate YES -simDrive 1 -simSpeed 8 -trafficFixture "jam=10:25:30"`, default refresh. Log (times of day, 8x speed):
- `TRAFFIC_DATA 9 tiles, valid for 10 s` then `TRAFFIC_CHECK ... reroute(saving_s: 729, closure: false)` at 11:05:00 (the jam on the route: one reroute); `TRAFFIC_DATA 8 tiles, valid for 9 s` / `stay` at 11:05:50; `7 tiles, valid for 9 s` / `stay` at 11:06:41: a refresh every 50 s, each with an expiry (the fixture serves max-age 10, so the overlay lives 10 s, not 60); no second reroute.
- The map layer ran passes while the route was active (`TRAFFIC_MAP`), and the drive ended with "You have arrived", after which the loop stops.
- The shared derived-data folder is overwritten by other agents' builds (my first drive installed a foreign, incomplete app: dyld could not load its debug library); the drive above used a copy of my own build taken right after it.

## Not verified
- The in-app check was one simulator drive, not a measurement: see "Simulator drive". Not seen in it: the ETA delay hook ending at max-age (covered by unit tests only) and the miss path (no failed refresh happened).
- Real TomTom tiles and their real `max-age` (60 s is taken from the interface note); the fixture serves `max-age=10`, so a fixture drive now sends overlays that last 10 s and refresh every 50 s (so it shows traffic a fifth of the time); `-trafficRefresh` can lower that for fixture runs.
- The route shown at plan time (before the drive) keeps the duration computed with traffic until it is planned again; it is a plan-time snapshot, not refreshed or dropped while the user looks at it (no refresh runs when not navigating).
- The monthly allowance counts what this app sent; other uses of the key are not seen.
