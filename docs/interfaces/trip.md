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

## Sharing a trip as a file

A trip can leave the device as one file, `<slug>.lowbridgetrip`. Its contents are the same `lowbridge.trip.v1` JSON as the store, pretty-printed (two-space indent, sorted keys).

Code: `TripExport`, `TripImport`, `TripImportOutcome`, `TripImportError` (`app/TripModel`, Foundation only).

- **Export.** `TripExport.write(_:toDirectory:)` validates, writes the file atomically into the given folder and returns its URL. `TripExport.data(for:)` gives the same bytes in memory. The file name is `TripExport.slug(from: trip.name)`: lowercase ASCII letters and digits, runs of other characters become one `-`, accents fold to their base letter, at most 60 characters, and `trip` when nothing is left. A name already taken gets `-2`, `-3`, and so on. An existing file is never replaced.
- **Import.** `TripImport.read(_:)` and `read(from:)` validate exactly like a stored trip (`Trip.decode`). Wrong schema or version, a malformed date, bad coordinates or numbers and similar throw the same `TripError` as the store. A file that cannot be read throws `TripImportError.unreadable`.
- **Into a store.** `TripImport.importTrip(_:into:)`, `importData(_:into:)` and `importFile(at:into:)` return an outcome:
  - `imported(trip)`: no trip with that id exists in the store; it is saved under its own id.
  - `importedAsCopy(trip, originalID:)`: the id is taken, or a file with that name exists but cannot be read. The trip is saved under a fresh id (UUID by default) and the original is left alone. Nothing is overwritten silently.

### Document type (for app wiring later; not implemented in app targets yet)

The app target is not changed by PL-10. When the app takes shared files, it needs:

- **UTI:** `com.lowbridge.trip`, exported as a conformance of `public.json` (and so `public.data`), with filename extension `lowbridgetrip`. Suggested MIME type `application/vnd.lowbridge.trip+json`. It is a document type, not a new kind of content, so other apps only see it as JSON.
- **Info.plist:** an exported type declaration for `com.lowbridge.trip` with `UTTypeTagSpecification` (`public.filename-extension` = `lowbridgetrip`), and a `CFBundleDocumentTypes` entry for it with `LSHandlerRank` = `Owner` and `LSItemContentTypes` = `com.lowbridge.trip`, so Files and the share sheet offer Lowbridge for the file.
- **Opening:** `onOpenURL` (or the document-open delegate) receives the file URL. Copy it into the app container first, then call `TripImport.importFile(at:into:)` on the trips store. Show `importedAsCopy` to the user so they know the trip was saved as a new copy.
- **Sharing:** write with `TripExport.write(_:toDirectory:)` into a temporary folder and hand the URL to the share sheet. The file is the only thing shared.
