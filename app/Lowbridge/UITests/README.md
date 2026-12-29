# UI tests (US-44)

An XCUITest target (`LowbridgeUITests`, scheme `LowbridgeUITests`) that drives the real app on an iOS Simulator.

**Run them (one command, from the repo root):**

```
app/scripts/ui_tests.sh                                   # all tests, on a simulator it creates and deletes
SIM=<udid-or-name> app/scripts/ui_tests.sh                # on a simulator you name (kept)
app/scripts/ui_tests.sh -only-testing:LowbridgeUITests/DriveTests/testSimulatedDriveArrives   # one test (extra args go to xcodebuild)
```

Needs Xcode with an iOS Simulator runtime and `python3`. It builds the fixture, boots the simulator, sets its location to the start of the
test drive, allows location for the app and runs the scheme. A run takes a few minutes (the cold build is most of it).

**What the tests see (no data download, no network, no sound):**

| Launch argument | What it does |
|---|---|
| `-uiFixture <dir>` | installs `durham-ui.graph` (the committed `tests/regression/durham.graph`) and `durham-ui.search.sqlite` (599 real Durham places and two made-up parking lots near the test destination, built from `app/TripPlanner/Tests/.../durham_places.json` by `make_fixture.py`) as the region `uitest-durham`, and clears saved places |
| `-activeRegion uitest-durham` | uses that region |
| `-walkTiles <dir>` | walk tests only: walking routes are read from the committed `WalkTiles/` (downtown Durham, cut by `make_walk_tiles.py`) |
| `-voiceMuted YES` | voice muted for the run (a launch argument is never saved, so the real setting is untouched) |
| `-tilebase http://127.0.0.1:9 -cellbase http://127.0.0.1:9 -nocells YES` | network cut: the map and cell servers are a closed local port, so every request fails at once |
| `-route lat,lon,lat,lon -simDrive 1 -simSpeed 8 -simMiss 6` | existing debug arguments: plan a route, drive it with the in-app route simulator at 8x, miss maneuver 6 |
| `-uiTest YES` | adds an invisible `uiStatus` element whose value is `engine=ready route=1 navigating=1 reroutes=0 arrived=0 sim=1 voiceMuted=1`, so tests wait on state instead of banners |

**Flows covered** (`LowbridgeUITests.swift`): open map; search and plan a route; start guidance and end it; turn list; simulated drive to
arrival; missed turn, reroute and arrival; a Beginner's picture card and speaker button; walk to a pin and arrive; "Walk there" after a drive; Settings > Advanced > Send diagnostics (report has no coordinate-shaped number, share button present).

**Beginner coaching, by eye:** `SIM=<udid> app/scripts/beginner_check.sh <out dir>` plays short made-up drives with stops at lights and signs and
takes a screenshot at every cue.

**Not covered here:** the CarPlay scene (needs the CarPlay entitlement and its own simulator window), cells from a local fixture (see
`results/nav/NAV-13.md`), and anything needing sound or a real GPS.

CI: `.github/workflows/ui-tests.yml`, by hand and nightly, never on pull requests (macOS runners are scarce, LB-085).
Files in `Fixture/` are generated and git-ignored.
