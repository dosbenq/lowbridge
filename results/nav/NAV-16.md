# NAV-16: split RouteModel along its seams (Wave 0 refactor)

Pure refactor of `app/Lowbridge/Lowbridge/Routing.swift`, the file eight US stories would otherwise all edit.
No behaviour change: code moved verbatim into extensions and two small types; the only edits inside moved code are
the access modifiers (see below) and one call site (`derivedSpeed`).

## Line counts (Swift lines, `wc -l`)

| File | Before (origin/main ebb90d6) | After |
|---|---|---|
| `Routing.swift` (RouteModel state, engine lifecycle, fix intake, navigation start/stop, compute, route set/clear) | 828 | 411 |
| `RouteService.swift` (RouteService, Stop, CameraCommand) | - | 102 |
| `RouteModel+Lanes.swift` (lane estimate and lane stage) | - | 78 |
| `RouteModel+FreeDrive.swift` (free drive, speed badge) | - | 89 |
| `RouteModel+Reroute.swift` (reroute policy, `adopt`, beyond-region codes) | - | 83 |
| `RouteModel+Trip.swift` (stops, destination, reset, saved-trip request, remaining stops) | - | 63 |
| `RouteModel+Alternatives.swift` (alternatives, live traffic) | - | 60 |
| `LocationService.swift` (notable-move rule, derived speed) | - | 24 |
| Total | 828 | 910 |

The hot file shrank 51%. Where each future story now lands: US-01/24 `LocationService`/`Routing.swift` fix intake,
US-12/21 `+Alternatives`, US-28 `+Trip`, US-29 `+Reroute`, US-18 `+Trip`.

## What changed besides moving code
- `private` dropped on RouteModel members that the extension files use (Swift cannot see `private` across files), and
  `private(set)` dropped on the properties extensions assign. This widens access inside the app target only.
- `lastFix`/`derivedSpeed` moved into `LocationService` (stored as `RouteModel.location`); `setHere`'s 0.00005 threshold
  became `LocationService.isNotableMove`. Same arithmetic.
- `project.pbxproj`: seven new file references, one commit.
- Not extracted as separate types (stored properties must stay in the class): trip persistence on disk is still
  `PlacesStore`/NAV-5's saved trips; a `RerouteGate` type was not made, `rerouteRetryAt` stays a RouteModel field.

## Verification
- App builds for the simulator (Debug, `xcodebuild`, BUILD SUCCEEDED) on the tree rebased over NAV-6 (#335). It was not rebuilt after the
  final clean rebase over NAV-13 (#334), which touched neither Routing.swift nor the new files.
- Simulated drive (muted, route simulator `-simDrive 1 -simSpeed 8 -simMiss 2`) on the NC graph, Raleigh to Durham: first route in
  337 ms, spoken prompts (log lines `muted=1`) with NAV-6's chained wording, a reroute after the missed turn (1954 ms wall, engine 123 ms)
  and prompts on the new route. Not compared against a drive on the unrefactored build: the machine was at load ~1000, so no
  timings are comparable; "as before" rests on the code being moved verbatim.
- Package tests were NOT run: no package file changed (app target only). Machine load made a full run impractical.

## Not done
- No separate types for reroute policy or trip persistence (stored properties stay in the class); extensions only.
- No baseline drive for a side-by-side comparison.
