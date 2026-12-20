# Day split (PL-5)

Splits one ordered route into driving days by a maximum drive time per day. Pure functions, Foundation only, no network.
Code: `app/TripDays` (`LowbridgeTripDays`, `swift test` there).

## Input: `DayRoute`

- `points`: `[lat, lon]` pairs, WGS84, at least 2 (same convention as [sketch.md](sketch.md) and the polyline of a route, [route.md](route.md) but lat first).
  A closed loop repeats its first point as its last and needs no special handling.
- Time and distance per vertex, one of three ways:
  - `cumulativeDurationS` + `cumulativeDistanceM`: one value per vertex, start at 0, never decrease;
  - `segmentDurationsS` + `segmentDistancesM`: `points.count - 1` non-negative values each (summed for you);
  - `totalDurationS` only (constant-speed fallback): distances from the polyline (haversine), time spread in proportion to distance.
- `mustStops`: vertex indices of user stops (`nearestVertex(to:)` snaps a coordinate). Optional.
- Anything else throws `TripDaysError`: `tooFewPoints`, `invalidPoint(index:)`, `invalidValues`, `invalidMustStop`, `invalidLimit` (limit not a positive finite number).

`DaySplitOptions`: `maxDriveHours` (default 6) and `maxDriveHoursPerDay` (`[dayIndex: hours]`, 0-based, overrides the default for that day).

## Output: `DaySplitter.split(_:options:) throws -> [TripDay]`

Each `TripDay`: `index`, `startIndex`/`endIndex` (polyline vertices; a day ends where the next starts), `startPoint`/`endPoint`,
`distanceM`, `durationS`, `points` (the slice, both ends included), `limitHours`, `overLimit`, `endsAtMustStop`.
Split points are always polyline vertices.

## Rules

1. Greedy: a day goes as far as its limit allows.
2. Never over the limit, unless one segment alone is longer than it: that segment becomes its own day with `overLimit = true`.
3. Must-stop preference: if a must-stop lies in the last 25% of the day's window (drive time from the day's start at least 75% of the limit)
   and the day does not already reach the end, the day ends at the latest such stop.
4. Balance: if the last day is under 25% of its limit (and there are 2+ days), the same number of days is kept and the effective limit is lowered
   (binary search) until the days are as even as possible. Days never get longer than the limit. Skipped when it would not lengthen the last day.
5. Deterministic: same input, same output. Example: 14 h at limit 6 is 6 + 6 + 2; 12.5 h is about 4.2 + 4.2 + 4.2.
