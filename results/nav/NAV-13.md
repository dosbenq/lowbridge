# NAV-13: UI tests in CI (US-44) and on-device diagnostics (US-43)

## What was built
- **UI test target** `LowbridgeUITests` (scheme `LowbridgeUITests`, `app/Lowbridge/UITests/`). One command: `app/scripts/ui_tests.sh`
  (creates its own simulator, builds the Durham fixture, sets the simulator location, runs the scheme, deletes the simulator).
  Documented in `app/Lowbridge/UITests/README.md`.
- **Fixture region**: `-uiFixture <dir>` installs the committed `tests/regression/durham.graph` and a 599-place search index
  (built by `make_fixture.py` from the committed TripPlanner `durham_places.json`) as region `uitest-durham`. No `data/` file is read.
- **Launch arguments**: voice muted (`-voiceMuted YES`), network cut (`-tilebase`/`-cellbase` a closed local port, `-nocells YES`),
  route simulator (`-simDrive 1 -simSpeed 8 -simMiss 6`, existing), `-uiTest YES` (invisible `uiStatus` element with the route model's state).
- **Diagnostics** (`Diagnostics.swift`): About > Send diagnostics shows a plain-text report (app/iOS/device versions, data version, counters:
  launches, routes planned, guidance started, reroutes, arrivals; one line per saved MetricKit payload) with a share button; About > Delete
  diagnostics. MetricKit payloads are saved as files on the device (max 30). No network call, no SDK. Allowlist, not a scrubbed log.
  PrivacyView and PRIVACY.md updated.
- **CI**: `.github/workflows/ui-tests.yml`, `workflow_dispatch` plus nightly cron, never on pull requests; PR CI is unchanged (the
  `apple` path filter in `ci.yml` does not include these files).
- `project.pbxproj`: one commit (new target, 2 app files), new entries inserted at the top of each section; shared scheme is a new file.

## Measured (simulator "iPhone 17", iOS 27.2, Debug build; the Mac was under heavy load, load average 200 to 800, so times are inflated)
| Test | Flow | Result | Time |
|---|---|---|---|
| CoreFlowTests.testOpenMap | open map, engine ready, muted, controls | pass | 53 s |
| CoreFlowTests.testSearchAndPlanRoute | type, pick result, route planned from the location | pass | 27 s |
| CoreFlowTests.testStartGuidanceAndEnd | Start, guidance panel, End | pass (after a test fix; 2nd run) | 72 s |
| CoreFlowTests.testTurnList | turn-by-turn list | pass | 25 s |
| DriveTests.testSimulatedDriveArrives | route simulator x8 to arrival | pass | 81 s |
| DriveTests.testMissedTurnReroutesAndArrives | missed turn, reroute, arrival | pass | 109 s |
| DiagnosticsTests.testDiagnosticsReportHasNoCoordinates | report text has no coordinate-shaped number after a route was planned | pass | 65 s |

7 of 7 green. The first full run had one failure in my own test (it expected the maneuver card with a location that does not move); fixed
and the test re-run alone, green. Whole suite: 414 s in the full run (6 of 7 passing, then the 7th re-run). After the rebase on main (NAV-5, NAV-9)
the search flow failed once on a brand-new simulator (location permission granted before the app was installed is lost: route stayed 0). `ui_tests.sh` now builds, installs, then grants and sets the location; the search flow passed again on a fresh simulator after the rebase (script-created simulator, deleted at the end). The other six were not re-run after the rebase.

## Not done / limits
- **Cells from a local fixture: not done.** `-cellbase` only takes an HTTP(S) URL (range reads on an R2 layout); a `file:` seam in `CellSource`
  would need `FileByteSource` plus a Durham cell pmtiles fixture and a matching `cell-components.json`. The suite runs on the region graph
  with cells off. The existing Regions fixtures (`Fixtures/cells/*.pmtiles`) are not Durham.
- **CarPlay scene** is not tested (needs the entitlement and a CarPlay window). Mute is only checked as a launch state, not toggled (a toggle persists).
- The map itself is not asserted (no tiles in the fixture; the bundled world skeleton draws). No screenshot comparison.
- MetricKit payloads cannot be produced on the simulator, so the saved-payload path is unexercised (the report shows 0 files). The crash-in-Organizer
  done-when of US-43 needs a TestFlight build and the team id; not testable here.
- The nightly workflow cannot run until it is on main; it has not run on a GitHub runner.
- Search results with duplicate names (two Durham Bulls Athletic Park entries in the fixture) are picked by first match.
- Needs the simulator location (`simctl location set`) done by the script; running the test target from Xcode directly does not set it.
