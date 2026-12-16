# app

The iPhone app (CarPlay later). `Lowbridge/` is a SwiftUI app with an offline vector map of North Carolina:
MapLibre Native iOS 7.1.0 (Swift Package Manager) draws a Protomaps PMTiles extract kept in the app's Documents folder.

- `Lowbridge/Lowbridge.xcodeproj`: hand-written project, one target, iOS 17+.
- `Lowbridge/Lowbridge/MapStyle.swift`: small driving style (day and night palettes) for the Protomaps v4 schema; follows the system color scheme.
- `Lowbridge/Styles/`: switchable map looks (LB-021: Classic, Depth, Night drive, Terrain) built on `MapStyle`, the shared signature route line, and a sample route (`sample-route.geojson`). Picked from the menu under the info button.
- `Lowbridge/Lowbridge/MapAssets/`: Noto Sans glyphs (Latin ranges, SIL OFL, `OFL.txt`) and the Protomaps v4 light sprite (MIT, derived from tangrams/icons), both from [protomaps/basemaps-assets](https://github.com/protomaps/basemaps-assets). Nothing is fetched at runtime.
- `scripts/get_nc_tiles.sh`: fetches the `pmtiles` CLI (sha256-pinned), extracts NC (zoom 0-14 by default, 372 MB; `MAXZOOM=15` gives 798 MB) from the newest Protomaps daily build into `data/lb013/nc-z<MAXZOOM>.pmtiles`; with `--sim` it builds, installs into the simulator and copies the file into Documents.

Vehicle profile (LB-030, `results/m3/LB-030.md`): the chip at the top of the route sheet opens `VehicleProfileView` (car, van, three U-Haul truck presets, custom; ft/in/lb or metric); `VehicleProfile.swift` holds the model, persistence and the engine `Vehicle`.

Routing (LB-022, `results/m2/LB-022.md`): the app links `engine/swift/LowbridgeEngine` and `app/Search` as local packages and reads `north-carolina.graph` and `north-carolina.search.sqlite` from the active region folder (`Documents/regions/<id>/`, see `docs/interfaces/regions.md`).
`scripts/sim_data.sh [--build] [launch args]` installs both, the speed factors and the tiles (and terrain if built) into the region folder `Documents/regions/north-carolina/` with an `installed.json`, so the region list shows it (and removes old flat files; the app also migrates flat files on launch, #134; the graph comes from `data/m5/` (graph 1.3: exit numbers and sign text, speed limits and road features, car ferries with boarding wait, curvature and gradient)) into a simulator (the search index comes from `data/m8/north-carolina.search.sqlite` (search 1.2: town fallback of #146, stop categories and brands of #112, atm/parking/hotel of #168), override with env `SEARCH`; env `SIM`, name or UDID; `--build` builds Release, installs and allows location). Long-press sets the start, a second long-press the destination; the search field sets the destination from the current location.
Engine and search run on their own background queues; `RouteSource.swift` feeds the live route into the looks' signature route source (`-sampleroute` shows the LB-021 demo route instead). More launch arguments: `-route lat,lon,lat,lon`, `-fly <s>`, `-routeloop <s>`.

Run in the simulator: `app/scripts/get_nc_tiles.sh --sim` (env `SIM="iPhone 18 Pro"`). Launch arguments: `-fps` shows the frame meter, `-camera lat,lon,zoom` sets the start view.
On a phone: see `results/m2/LB-013.md`. Map data © OpenStreetMap contributors (ODbL) and Protomaps basemap credit: shown in small text at the bottom-right of the map (links to openstreetmap.org/copyright), in the About sheet (info button, top-right), and in MapLibre's own attribution sheet (the info button beside the text).

Looks (LB-021, `results/m2/LB-021.md`): `-style classic|depth|night|terrain` picks one at launch, `-camera lat,lon,zoom,pitch,bearing` also takes tilt and heading, and `-bench` runs a scripted pan, zoom and pitch and logs fps per second.
Terrain needs `terrain.pmtiles` (41 MB, NC z5-10 and Triangle z11-12) in the region folder next to `nc.pmtiles` (`sim_data.sh` copies it from `data/lb021/`): `python3 -I app/scripts/get_terrain.py` builds it in `data/lb021/` from the keyless AWS Terrain Tiles. Without it, the Terrain look draws without hillshade.
Terrain credit (3DEP, SRTM, GMTED2010 courtesy of the U.S. Geological Survey; ETOPO1 courtesy of NOAA) is shown on the map with the Terrain look, in About and in MapLibre's attribution sheet.
`app/scripts/make_sprite.py` adds the dark night shields and the route arrowhead to the bundled sprite; `app/scripts/make_sample_route.py` makes the sample route from the NC OSM extract.

CarPlay (LB-032, `results/m3/LB-032.md`): `Lowbridge/CarPlay/` holds a CarPlay navigation scene (map, trip preview, guidance from the route's maneuvers via `GuidanceAdapter`). It needs Apple's `com.apple.developer.carplay-maps` entitlement (#8) to run; the entitlement file is applied to simulator builds only.

Guidance (LB-027, `results/m3/LB-027.md`): **Start** on the route sheet (or `-navigate` at launch) follows the location with a heading-up, tilted camera.
`Guidance.swift` snaps each fix to the route and finds the upcoming maneuver; `ManeuverCard.swift` shows it (distance, instruction, road; the lane strip goes in its marked slot).
Two fixes in a row more than 40 m off the route reroute from the current position. CarPlay's `GuidanceAdapter` gets one `update` per fix.
Simulated drive: `app/scripts/play_drive.sh` plays `scripts/durham-drive.gpx` (2.9 km through Durham, with one missed turn) with `simctl location` (env `SIM`); launch with
`-route 36.004622,-78.919453,35.9917,-78.9046 -navigate YES`. `scripts/make_drive_gpx.py` regenerates the GPX from engine routes.


Spoken prompts (LB-028, `results/m3/LB-028.md`): `app/Guidance` `VoicePrompts.swift` (pure: text, thresholds by leg speed, once-only, mute) and `VoiceGuide.swift` (thin AVSpeechSynthesizer adapter, on-device voices, ducking). Mute button on the guidance card, saved. Checks: `swift test` in `app/Guidance`.

Road warnings (LB-041, `results/m4/LB-041.md`): `app/Guidance` `RoadWarnings.swift` (what the chip under the maneuver card shows: signs, signals, rail crossings, school zones, hazards, legal speed cameras, the vehicle's limits, tight or avoided ones highlighted; held in the lane stage) and `RoadWarningVoice.swift` (spoken alerts that never talk over a turn prompt, logged as `VOICE_WARN`); `RoadWarningChip.swift` draws the chip, the route sheet summary and the About > Road warnings settings.

Stops along the route (LB-063, `docs/interfaces/along_route.md`, `results/m7/LB-063.md`): `app/AlongRoute` ranks places of a category or brand by the minutes they add to the current route (`Engine.detours` + `SearchIndex.places(matching:)`). Typed in the search field while a route exists, "coffee on my route" or "gas along the way" lists the best 5 as "+N min"; picking one adds it as a stop. `swift run -c release along-route-bench GRAPH SEARCH.sqlite` times it.

Preparing map (#182, `results/m6/I-182.md`): after launch and after a region reload the engine builds its snap index (`Engine.prepare(progress:)`); the route panel shows "Preparing map NN%" meanwhile, the map stays usable, and a route asked for in that time starts when the engine is ready. The engine target is built with `-O` in the app's Debug configuration too (`unsafeFlags` in `engine/swift/LowbridgeEngine/Package.swift`; comment it out to step through engine code), so a Debug run prepares in about 1 s instead of 20-27 s.
Trip solver (LB-064, `docs/interfaces/trip_plan.md`, `results/m7/LB-064.md`): `app/TripPlanner` turns a voice `TripRequest` into a plan (matched names, stop order, legs, arrival, fuel and deadline conflicts with options). Not linked into the app yet (the plan card is #115). `swift test` in `app/TripPlanner`.

Parser spike (LB-061, `results/m7/LB-061.md`): `ParserSpike/` is a separate small Xcode project that runs Apple's Foundation Models over the 60 cases of `tests/voice/requests.jsonl` (and a 33-case dev set, `tests/voice/dev_requests.jsonl`) and writes `lb061-outputs-<strategy>.jsonl` for `scripts/voice/score.py`. `ParserSpike/run_on_device.sh` builds, installs, runs and scores it on a connected iPhone. Result: no-go on iOS 26.6.2 (25.7% of fields vs the 90% gate).

Lane changes and record mode (LB-070, `docs/interfaces/lane_change.md`, `results/m8/LB-070.md`): `app/Guidance` `LaneChangeDetector` finds lane changes in CoreMotion yaw rate (pure Swift, synthetic drives in `SyntheticMotion`); `MotionRecorder.swift` and `MotionRecordingView.swift` (About > Lane testing > Motion recording) log motion and GPS to `Application Support/motion-logs/` on the phone, off by default, shared only by the user. `swift run -c release lane-change-eval` in `app/Guidance` scores the detector on synthetic drives or replays a log (`--log`).

Free drive (LB-046, `results/m5/LB-046.md`): with no route, the speed limit badge, the warning chip and curve alerts for the road ahead, read from the horizon's most probable path (`AheadGuidance.update(route: nil, ...)` on the matched road). `app/Guidance` `FreeDrive.swift` holds `FreeDriveTrigger` (starts after 4 s above 5 m/s, or the **Free drive** button; ends when a route starts, the driver ends it, or the car has not moved for 3 minutes, judged on a timer as well as on fixes) and `FreeDriveAlerts` (the horizon's features, a vehicle limit it does not clear and a curve taken faster than its advisory speed, as the same `RoadWarning`s the route uses). The chip sits under the search bar, spoken alerts use the road-warning rules and the voice mute (`VOICE_WARN ... free`), and `FreeDrive.swift` in the app draws the button and the About setting. Launch arguments: `-freedrive YES` starts it, `-freedriveStop <s>` sets the stopped time that ends it. `scripts/make_free_drive_gpx.py` writes a GPX for `play_drive.sh`; `scripts/free_drive_device_run.sh` is the device battery run, not run yet.

