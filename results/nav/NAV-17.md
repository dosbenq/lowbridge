# NAV-17: free drive on graph cells, and positioning that survives bad GPS

Audit finding (NAV-6): with only graph cells installed (no region graph) nothing matched the car when no route was planned, so no speed limit, signs or warnings outside a trip. US-24: no handling of tunnels, urban canyons, parking structures.

## What was built

| Piece | Where | Notes |
|---|---|---|
| Cell window policy and builder | `engine/.../Cells/CellWindow.swift` | Pure `CellWindowPolicy`: the local cell under the car, plus neighbours within `3.5 km + speed x 12 s` of the car and cells on the heading line up to 9 km ahead; at most 4 cells; a held cell is kept while within 8 km (a drive along a cell edge does not swap). `CellWindow.build` fetches, decodes (scratch-mapped, `maxCached` 6) and joins local cells only. |
| Road-following dead reckoning | `engine/.../PathAdvance.swift` | `MapMatcher.advance`: moves a matched road position on by metres, through junctions by the way that bends least. |
| App wiring | `app/Lowbridge/CellFreeDrive.swift`, thin hooks in `Routing.swift`, `RouteModel+FreeDrive.swift`, `RouteModel+Reroute.swift` | Own serial queue (userInitiated). Region graph first; the window's matcher when no region is installed or after 3 fixes in a row with no region road. New matcher and horizon per window, the last 8 fixes replayed into it. The window is released when free drive ends, a route starts, or a cell route is adopted (one joined graph in memory). Cells two windows ahead are fetched to the disk cache only (never decoded). History is not used on the cell graph (it is keyed to the region graph). Warning and sign keys are way-based, so a rejoin does not re-speak or flicker. |
| Position keeper | `app/Guidance/PositionKeeper.swift` | Accuracy gate (65 m), plausibility gate (a fix beyond what the speed allows is ignored until 4 fixes agree), dropout after 2.5 s, dead reckoning at the last speed for up to 75 s ("approximate"), then "lost" (position held, none invented). Recovery: first good fix is taken if near the estimate; a far one needs 4 agreeing fixes; after "lost" the first good fix is taken. |
| App positioning | `app/Lowbridge/Positioning.swift` | The timer is armed by each believed fix to fire 2.5 s later, so it never fires while fixes come. In a dropout it fires 1 Hz and moves the car along the route (navigating) or the matched road (free drive) through the normal fix path. Orange dot + "Approximate position" chip (`ApproxPosition.swift`). |
| Simulator drive | `app/Lowbridge/GPXDrive.swift`, `scripts/nav/gpx_variants.py` | `-gpxDrive <file> -gpxSpeed n -gpxDelay s`: a GPX with timestamps (gaps honoured) and optional `<acc>` replayed into `RouteModel.fix`; no route needed. Debug launch argument only. |

## Evidence

Mac, real US cells (`data/ww20/cells`), GPX made from a cell route, matcher + horizon, no route (`CellWindowDriveTests`, files in `NAV-17-data/`; the Mac was heavily loaded, so build times are an upper bound):

| Drive | Fixes | Matched | Speed limit known | Window builds | Max cells | Build s (max / mean) |
|---|---|---|---|---|---|---|
| Chicago, Loop to O'Hare (I-90) | 1455 | 100% | 63% | 2 | 2 | 5.5 / 4.9 |
| Dallas, downtown to Plano (US-75) | 1408 | 100% | 83% | 3 | 2 | 10.4 / 7.2 |
| Rural Montana, Missoula to Hamilton (US-12/93) | 2799 | 100% | 93% | 5 | 3 | 0.25 / 0.18 |

Simulator (iPhone 17, iOS 27.2, own simulator, no region graph installed, network on, cells fetched from the bucket, voice muted). GPX at 4x (8x Montana):

| Run | Result |
|---|---|
| Chicago | Speed limit 55 on the Kennedy, current speed shown: `img/nav17-chicago-limit.png`. First window 1.4 s after the first fix (quiet Mac). |
| Dallas | Speed limit 65 on US-75: `img/nav17-dallas-limit.png`. Windows: 1 cell 1.1 s, then 2 cells 1.8 s (9 MB read). |
| Montana | Speed limit 65 on US-12: `img/nav17-montana-limit.png`. Windows 0.7 s. |
| Tunnel (Chicago, 61 s without fixes at 1x) | `POSITION dropout: dead reckoning at 20.1 m/s`, the orange dot keeps moving along the Kennedy with the chip and the limit: `img/nav17-tunnel-approximate.png`; `POSITION recovered after 55 dead-reckoning ticks`; not lost. |

The first run after a cold launch under load average 900 and a `.utility` queue took 83 s to build the first window (decode 33 s, join 49 s); the queue was moved to `.userInitiated` (as `CellDirections`) and the same window built in 1 to 2 s at load under 20. Under heavy load the first window can therefore arrive late.

Memory (simulator resident size, which is not iPhone footprint): idle app 434 MB; during free drive the logged resident peaks were Chicago 547, Dallas 662 (two cells, 272k nodes, 662k edges), Montana 438, tunnel 503 MB. The Mac test process grew 90 to 170 MB over a drive. The old window is let go when the next arrives, so the swap moment holds both graphs (that is where the Dallas peak is). A phone measurement is not done.

Battery-relevant timers: no new timer while fixes arrive (the dropout timer is rearmed per fix, not periodic). In a dropout one 1 Hz tick, for at most 75 s (55 ticks in the tunnel run). The existing 5 s free-drive clock is unchanged. The cell worker runs only when the car nears a cell it does not hold (3 builds in a 25 km Dallas drive) and prefetches two cells ahead to disk only while moving 8 m/s or more. Main-thread cost per free-drive fix on cells: avg 0.4 to 1.5 ms after the first window (first window 4 to 6 ms avg, max 97 ms).

Tests:
- `CellWindowTests` (7, policy; incl. a drive along a cell edge swaps at most 3 times), `CellWindowDriveTests` (US cells, skipped without them), `MatcherParallelRoadTests` (Durham: 8 motorway/trunk edges with a lower road 12 to 40 m beside them, fixes pulled 60% toward the frontage road plus 6 m noise: 59 of 59 matched to the highway), `PositionKeeperTests` (8: tunnel 60 s, cap/lost, canyon, bad accuracy, parking-structure exit, stray fix after a tunnel, parked car, path). Full `swift test` results are in the PR body.

## Not done / not verified

- No iPhone run: memory, battery and timing are simulator and Mac numbers only.
- Curve alerts cannot fire on US cells (no shape files, NAV-6); speed limit, signs and warnings are what the cells give. Rural limits are untagged in places (Chicago 63% of fixes had a limit).
- On the simulator only the free-drive path of dead reckoning was run (tunnel). Dead reckoning along a planned route, the urban canyon and the parking-structure exit are covered by the keeper replay tests on the Durham to Raleigh route, not by a simulator drive. `dallas-canyon.gpx` and `dallas-garage.gpx` are in the data folder but were not played on the simulator.
- The keeper cannot tell a consistent 200+ m offset that lasts for seconds from a real relocation; tests use jumpy multipath. Smaller errors (under about 180 m) are left to the matcher.
- The orange dot is drawn apart from MapLibre's own location dot, which stays at the phone's last fix; a simulated GPX drive has no system location, so its position is drawn by the app.
- Cars beyond an installed region's edge use cells after 3 fixes with no region road (implemented, not driven on the simulator).
- The first window is not ready for the first seconds of a drive (1 to 2 s quiet, longer on a loaded Mac or a slow network); an offline phone with no cached cells shows nothing (retry every 20 s).
- Dead reckoning does not use CoreMotion.
