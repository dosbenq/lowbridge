# NAV-24: arrival and parking (US-27)

Before: arrival was a card that said "You have arrived". Now the arrival says which side of the street the destination is on, lists
parking near it from the place data on the phone, frames the car and the destination pin, offers Apple Maps walking directions and a
"Park here" memory, and shows a trip summary.

## What was built

| Piece | Where |
|---|---|
| Side of street, parking ranking, trip odometer, parked-car store (pure logic, no CoreLocation) | `app/Guidance/Sources/LowbridgeGuidance/Arrival.swift` |
| Unit tests (22) | `app/Guidance/Tests/LowbridgeGuidanceTests/ArrivalTests.swift` |
| Arrival state, parking search (`PlaceSearch.parking`), panel, parked-car row | `app/Lowbridge/Lowbridge/ArrivalSession.swift` (new, one file) |
| Thin hooks | `Routing.swift` (6 lines), `ManeuverCard.swift`, `RoutePanel.swift`, `LowbridgeApp.swift`, `UITestHooks.swift` |
| UI test and fixture | `UITests/LowbridgeUITests.swift` (`testArrivalSideParkingAndParkHere`), `make_fixture.py` |

How each part works:
- **Side of street.** The direction of travel is the last 15 m or more of the route line; the destination is the pin the route was asked for.
  Lateral offset = pin relative to the end of the route, projected on the left normal. No side is given when the offset is under 6 m (on the
  road), when the pin lies more ahead or behind than beside (lateral under half the along-track distance), when it is over 120 m from the
  route end, or when the route end has no direction.
- **Arrival latch.** The first fix within 20 m of the end latches the arrival. After it the card stays, no off-route/reroute fires (a car pulling
  into a lot used to be able to start a reroute) and the traffic-reroute loop is cancelled.
- **Camera.** At the latch the follow camera stops and the map frames the car and the pin (about 500 m across, so a walk of 200 m fits).
- **Voice.** The arrival prompt (spoken 60 to 200 m before the end) becomes "You have arrived. Your destination is on the right". Voice stayed muted;
  the muted log line was read.
- **Parking.** One category search (`parking`, OSM `amenity=parking` in the search index, so Overture lots too where the index has them) around the
  destination, once, at the latch. Three different answers: lots within 600 m (nearest first, at most 3, a lot mapped twice counted once), none
  within 600 m while the data covers the place, and "no place data on this phone for here" (index missing, answer incomplete, or the search threw).
  Nothing is invented: a lot is shown only if the index has it.
- **Walk.** "Walk" opens Apple Maps with walking directions to the destination (`MKMapItem.openInMaps`, walking mode) from where the phone is.
  Each parking row drives there instead (ends this trip, plans a route to the lot, Start begins it).
- **Park here.** Saves the phone's position (not the destination's), the time and the destination name in `Application Support/parked-car.json`:
  one spot, excluded from backups, never sent anywhere. "Your car" row with walk and forget shows when there is no route; About > Clear
  saved places also clears it. PRIVACY.md updated in the same change. Diagnostics is an allowlist and does not read it; the diagnostics UI test passes.
- **Summary.** Distance and time are summed from the fixes (a reroute counts what was driven), plus the arrival time.

## Measured

| Check | Result |
|---|---|
| Package tests, `ArrivalSideTests`, `ParkingRankerTests`, `TripOdometerTests`, `ParkedSpotTests` | 22 run, 0 failures |
| Side, six headings (N, E, S, W, 37, 215 degrees) x left/right, hand-built geometry | all correct |
| UI test drive (Durham fixture, Durham Bulls Athletic Park), side | `ARRIVAL side=right lateral=-53.8 m along=-0.3 m` (log); voice log: `You have arrived. Your destination is on the right` (`muted=1`) |
| Same side checked on the map, not from the app's own text | screenshot 1: the route ends heading north-east, the pin is south-east of the end = on the right |
| Second drive, 0.7 mi trip to a point in the fixture | `side=right lateral=-24.9 m`; parking state "none within 0.4 mi" (screenshot 2) |
| Trip summary, drive 1 | 2.3 mi, 4 min (simulated clock; the test runs the drive at 8x) |
| Parking in the fixture | the two lots are made up for the test and named "UI test parking A/B" (70 m and about 180 m; the real Durham places in the fixture have no `amenity=parking` near the test destination); the list showed them nearest first at 220 ft and 580 ft |
| UI tests run (iPhone 17 simulator, no network) | CoreFlow (4), Drive (3, including the new one), Diagnostics (1): all passed. The new test failed twice on its own assertions (a query matching two elements; the side line's accessibility label) and passed after the fixes; the other 7 were not re-run after those two test/accessibility edits, only the new test was |
| Mac load | other agents were building throughout; no timing was measured, only pass/fail |

Screenshots (simulated drive, no map tiles because the network is cut): `NAV-24-1-arrival-with-parking.png`, `NAV-24-2-no-parking-in-range.png`,
`NAV-24-3-your-car-saved.png`.

## Not done

- **Walk handoff not exercised.** The test asserts the Walk button exists; tapping it leaves the app for Apple Maps and was not tried on a simulator or a phone. Likewise
  "drive to this lot" from a parking row was not tapped.
- **Real parking data not checked.** Only the made-up fixture lots were shown. How many real lots the US search index has near a given place, and
  whether private lots are mixed in, was not measured. `PoiTags` carries no `access` tag, so private or customer-only lots cannot be filtered out.
- **No pin on a real map.** The screenshots have no basemap (tiles are cut in tests); the framing of the car and pin was seen only as route plus pin dot.
- **Side of street is an offset test, not a map-matched one.** A pin on the far side of a divided road or inside a block next to a different street would still get the
  side of the road the route ends on. No side is given for pins under 6 m from the road.
- **Voice** says the side only at the arrival prompt that exists today (60 to 200 m out); no new prompt at the moment of arrival. Not heard aloud (voice stays muted).
- **Stops:** `arrive_waypoint` (a stop mid-trip) gets no side of street; only the final destination.
- **Summary time** is the fix clock (simulated in the test), not a wall-clock stopwatch with pauses; no moving-time versus stopped-time split.
- **CarPlay** has no arrival panel changes.
- No GitHub issue for US-27 was found, so the PR uses `Refs` only.
- Full `swift test` of the Guidance package was started after the last change: see the PR for the result.
