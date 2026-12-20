# Trip file (`lowbridge.trip.v1`)

Written by the trip planner (PL-4 storage), read by cost splitting (PL-7) and the trip views. One trip per file, JSON, saved on the device as
`Documents/trips/<id>.json`. Keys are sorted and timestamps are fixed-format, so the same trip always encodes to the same bytes.

```json
{"created":"2023-11-14T22:13:20Z","days":[{"date":"2027-05-01","index":0,"legs":[{"distance_m":50000,"duration_s":2700,
"from":{"id":"a","kind":"start","lat":35.78,"lon":-78.64,"name":"Raleigh"},
"polyline":[[35.78,-78.64],[35.9,-78.7],[36.1,-78.9]],
"to":{"id":"b","kind":"overnight","lat":36.1,"lon":-78.9,"name":"Cabin","stay_nights":2}}]}],
"group":{"travellers":[{"id":"t1","name":"Sam","share_weight":1}],"vehicle":{"fuel_economy":{"unit":"mpg","value":28},"fuel_type":"gasoline"}},
"id":"trip-1","name":"Coast","schema":"lowbridge.trip.v1","start_date":"2027-05-01","updated":"2027-01-15T08:00:00Z","version":1}
```

## Fields

- `schema`: exactly `"lowbridge.trip.v1"`. `version`: integer, `1`. A change that old readers can ignore keeps `1` and adds optional fields; anything else bumps both.
- `id`: 1 to 64 characters of letters, digits, `-`, `_` (it is the file name). `name`: free text.
- `created`, `updated`: ISO 8601 UTC, whole seconds (`2027-01-15T08:00:00Z`).
- `start_date`: optional `YYYY-MM-DD`.
- `group.travellers[]`: `{id, name, share_weight}`; `share_weight` is finite and > 0 (1 = a full share, 0.5 = half). A traveller's cost share is their weight over the sum of weights.
- `group.vehicle` (optional): `fuel_economy` is `{"unit":"l_per_100km"|"mpg","value":n}` (n finite, > 0; mpg is US miles per gallon) and `fuel_type` is
  `gasoline`, `diesel`, `electric`, `hybrid` or `other`. `FuelEconomy.litresPer100km` converts either unit.
- `days[]`: at least 1. `index` is the 0-based position (must equal the array position). `date`: optional `YYYY-MM-DD`. `legs[]`: at least 1 per day.
- `legs[]`: `from` and `to` (stops), `polyline`, `distance_m` and `duration_s` (finite, >= 0).
- `polyline`: `[lat, lon]` pairs, WGS84 degrees, in driving order, at least 2, written with 6 decimals. Same pair order as `points` in
  [sketch.md](sketch.md) (`lowbridge.sketch.v1`), so a sketch's points or a snapped path can be a leg's polyline directly.
  A route response's `geometry` is GeoJSON `[lon, lat]` ([route.md](route.md)): `Leg.init(from:to:geoJSONCoordinates:distanceM:durationS:)` flips it.
- `stop`: `{id, name, lat, lon, kind, stay_nights?}`; `kind` is `start`, `waypoint`, `overnight` or `end`; `stay_nights` is an optional integer >= 0.

## Reading and writing

Readers must reject another `schema` or `version`, a malformed date, no days, a day with no legs, a polyline shorter than 2 points, a point or stop that is not
finite numbers within lat ±90, lon ±180, a point that is not exactly 2 numbers, and a non-finite or negative distance or duration. Writers validate before writing.

Code: `app/TripModel` (`LowbridgeTripModel`, Foundation only, `swift test` there): `Trip` (Codable, `validate()`, `encoded()`, `decode(_:)`), `Group`, `Traveller`,
`Vehicle`, `FuelEconomy`, `FuelType`, `Day`, `Leg`, `Stop`, `StopKind`, `TripPoint`, `TripError`.

## Storage

`TripStore` protocol: `list()`, `load(id:)`, `save(_:)`, `delete(id:)`. `FileTripStore(directory:)` is the file implementation; the app passes
`Documents/trips` (`FileTripStore.documents(in:)`), tests pass a temp directory. `save` validates, creates the folder and writes atomically, replacing a trip with the
same id. `list()` returns `TripListing`: readable trips newest `updated` first, plus `failures` (file name and message) for each `.json` file that is corrupt, has the wrong
schema, fails validation or whose name does not match its `id`. Those files are skipped, never fatal, and left on disk. `load` and `delete` of a missing id throw
`TripStoreError.notFound`; an unsafe id throws `badID`.
