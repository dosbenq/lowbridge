# Sketch file (`lowbridge.sketch.v1`)

Written by pen mode (PL-1), read by PL-2. One freehand stroke, simplified, as JSON:

```json
{"schema":"lowbridge.sketch.v1","name":"Sunday loop","points":[[35.7796,-78.6382],[35.7812,-78.6301],[35.7903,-78.6244]]}
```

- `schema`: exactly `"lowbridge.sketch.v1"`.
- `name`: free text. The file is saved as `Documents/sketches/<slug of name>.json` in the app.
- `points`: `[lat, lon]` pairs, WGS84 degrees, in drawing order, at least 2. Written with 6 decimals (about 0.1 m).
  A closed loop repeats its first point as its last.
- Readers must reject another `schema`, fewer than 2 points, or a point that is not 2 finite numbers within lat ±90, lon ±180.

Code: `app/Sketch` (`LowbridgeSketch`, Foundation only, `swift test` there): `SketchFile` (Codable, `encoded()`, `decode(_:)`, `write(to:)`, `read(from:)`),
`StrokeSimplifier.simplify(_:toleranceMetres:minSpacingMetres:)`.

Simplification: points closer than `minSpacingMetres` (default 5 m) to the last kept one are dropped, then Ramer-Douglas-Peucker with `toleranceMetres`
(default 50 m; the pen panel's Detail slider, 10 to 500 m). Distances are metres on a local plane around the stroke. The first and last touch are always kept.
A loop smaller than the tolerance collapses to its two (equal) end points.

App: the pencil button under the look picker turns pen mode on (`-pen YES` at launch). While it is on the map holds still, one finger draws,
a new stroke replaces the last one, and the panel shows touches → points, the tolerance, Clear, Save and a share button. Code in `Lowbridge/SketchPen.swift`.
`-pen YES -penDemo YES` feeds a synthetic stroke through the same path and saves it (screenshots on a simulator that cannot be touched from a script).
