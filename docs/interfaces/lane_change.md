# Lane changes and the motion log (`lane_change`)

**Status: v1** (LB-070, concept UI-5). The contract between the lane-change detector, the record mode that logs motion
on the phone, and the lane estimator (LB-069, concept UI-4) that consumes both. Code: `app/Guidance/Sources/LowbridgeGuidance/`
(`LaneChangeDetector.swift`, `MotionLog.swift`, `SyntheticMotion.swift`, `LaneChangeEvaluation.swift`); app glue in
`app/Lowbridge/Lowbridge/MotionRecorder.swift`. Results: `results/m8/LB-070.md`.

## Detector API

All of it is pure Swift in `LowbridgeGuidance` (no CoreMotion, no UI), so it runs in `swift test` and in replays. Types are
nested under `LaneChangeDetector` so they do not clash with the estimator's own types in the same module.

```swift
var detector = LaneChangeDetector()                    // LaneChangeDetector(config:) to tune
let sample = LaneChangeDetector.Sample(t: seconds,     // one clock, seconds, increasing
                                       rotationRate: SIMD3(x, y, z),   // CMDeviceMotion.rotationRate, rad/s, device frame
                                       gravity: SIMD3(x, y, z),        // CMDeviceMotion.gravity, device frame
                                       speed: gpsSpeed)                // latest CLLocation.speed in m/s, nil if none yet
if let e = detector.push(sample) { estimator.laneChange(e) }
```

- Feed every motion sample, in time order (50 Hz in the app; anything from 20 Hz up works). A gap over 0.5 s resets the
  detector, which then needs 2 s to settle.
- `push` returns at most one `Event`, within about 2 s of the change ending (`reportedAt`). The estimator should apply it at
  `reportedAt`; `start` and `end` say when the car moved.
- No events below 6 m/s (13 mph) or while the phone is being handled.

`LaneChangeDetector.Event`:

| field | meaning |
| --- | --- |
| `start`, `end` | seconds, when the sideways movement began and ended |
| `reportedAt` | seconds, the sample that confirmed it |
| `direction` | `.left` or `.right` (driver's view) |
| `lanes` | 1, or 2 for one continuous double change |
| `lateral` | estimated sideways shift in metres, positive to the left (typically 70 to 100% of the true shift) |
| `peakHeading` | rad, the largest angle between car and road during the change |
| `confidence` | 0.2 to 1: how well the swing fits a lane change. Use it as the probability the change happened; misses are more common than false detections (synthetic results, which depend on assumed driver weaving: see `results/m8/LB-070.md`) |

Feeding the lane estimator (`LaneEstimator`, LB-069; tested in `testEventsMoveTheLaneEstimate`): one call per lane, with the confidence as the precision,
`for _ in 0..<e.lanes { estimator.laneChange(e.direction == .left ? .left : .right, precision: e.confidence) }`.

In the app (LB-091): `LaneFeed` (`app/Guidance`) wraps the estimator for a route and `RouteModel` feeds it. A detector event goes in through `LaneFeed.laneChange(_:)` (the lines above); the detector itself runs in `LaneMotion` (CoreMotion, 25 Hz, on its own queue) while a lane stretch is near, in `MotionRecorder` while recording, and on synthetic motion in a simulated drive. 25 Hz is enough (`testDetectsLaneChangesAt25Hz`: both directions in every case, no event in 10 minutes of straight driving). The detector gets a new instance, with its 2 s warm-up, whenever motion is started again.

Diagnostics: `rejected` counts swings that were not lane changes by reason (`curve`, `turn`, `tooLong`, `notReturned`,
`shiftTooSmall`, `shiftTooLarge`, `tooShort`, `disturbed`, `slow`); `recentRejections` keeps the last 100 with times.

Not detected by design: a lane change while the road itself shifts sideways, or one that runs straight into a turn; a
lane change slower than about 15 s; a road taper that moves the car one lane width without a lane change looks like one
(the estimator can veto it with map lane counts).

## Motion log (record mode)

JSON Lines, UTF-8, one record per line, `k` names the kind. Written by `MotionLog.Writer`, read by `MotionLog.read`.
`t` is seconds since recording started, on one clock for all records (CoreMotion timestamps; GPS fix times are moved
onto it). Floats are trimmed (rotation 5 decimals, positions 7). About 8 KB a second at 50 Hz with attitude, about 30 MB an hour.

| `k` | fields | notes |
| --- | --- | --- |
| `h` | `format` ("lowbridge-motion"), `version` (1), `started` (ISO 8601), `motionHz`, `positions` (bool), `note` (optional) | first line, exactly once |
| `m` | `t`, `r` [x,y,z] rad/s, `g` [x,y,z] g, `a` [x,y,z] g, `q` [x,y,z,w] optional | `CMDeviceMotion` rotation rate, gravity, user acceleration, attitude (reference frame xArbitraryCorrectedZVertical) |
| `l` | `t`, `lat`, `lon` (only when `positions`), `acc` m, `spd` m/s, `sacc`, `crs` deg, `cacc` | a `CLLocation`; -1 means not valid, as in CoreLocation |
| `e` | `t`, `label` | a mark the user tapped: `left` or `right` (a lane change they saw: ground truth), `paused` (the app went to the background) |

Readers skip unknown kinds and damaged lines (a crash can cut the last line) and count them in `damagedLines`. A header
with a higher `version` is refused.

Replay: `MotionLog.Contents.detectorSamples()` gives detector samples (each motion sample with the latest valid speed),
`laneChanges()` runs a detector over them, `markedLaneChanges(before:)` turns the left and right marks into truths (the
`before` seconds up to each tap). The estimator replays the same file by walking `motion`, `locations` and `marks` in `t`
order. From the command line: `swift run -c release lane-change-eval --log ride.jsonl` (in `app/Guidance`).

## Privacy

Record mode is off unless the user starts it under About > Lane testing > Motion recording. Logs are written to
`Application Support/motion-logs/` (not the Files app; the folder is excluded from backups) and leave the phone only
through the share button on that screen. "Include positions" (on by default for the test ride) can be turned off to keep
only speed and heading. Each log and all logs can be deleted there. No log, synthetic fixture or test in the repo holds
a real position: tests use synthetic drives; `lane-change-eval --write-sample` writes a synthetic log with no positions.
