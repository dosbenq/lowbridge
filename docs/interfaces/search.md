# On-device search (addresses and places)

**Status: v1.** Contract between the search index builder (Python, `scripts/`), the Swift
module `LowbridgeSearch` and the app. Search runs fully offline on the phone against one
SQLite FTS5 file per region, as prototyped in LB-006 (`scripts/stage0/lb-006/build_fts.py`).

## Index file (`data/<region>.search.sqlite`)

SQLite 3 with FTS5 (ships with iOS). The app opens it read-only.

```sql
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
-- required keys: format='lowbridge-search', version='1', region, osm_timestamp, built_at

CREATE TABLE place(
  id      INTEGER PRIMARY KEY,
  kind    INTEGER NOT NULL,  -- 0 address, 1 street, 2 place (city, town, suburb), 3 poi
  name    TEXT NOT NULL,     -- "123 Main Street", "Durham", "Durham Station"
  context TEXT NOT NULL,     -- locality and postcode, e.g. "Durham 27701"; "" if unknown
  detail  TEXT NOT NULL,     -- place=city, amenity=cafe, ...; "" for addresses
  lat_e7  INTEGER NOT NULL,  -- WGS84, 1e-7 degree, same units as graph.md
  lon_e7  INTEGER NOT NULL,
  rank    INTEGER NOT NULL,  -- static importance 0-100 (places by population/type, POIs by type)
  osm_type TEXT NOT NULL,    -- 'n', 'w' or 'r'
  osm_id  INTEGER NOT NULL
);

CREATE VIRTUAL TABLE place_fts USING fts5(
  name, context,
  content='place', content_rowid='id',
  tokenize='unicode61 remove_diacritics 2',
  prefix='2 3'
);
```

The builder stores names as tagged (OSM spells out `Street`, `Road`). Abbreviations are handled
on the query side (see below), so the index stays small.

## Query

| Field | Type | Req. | Notes |
|---|---|---|---|
| `text` | string | yes | what the user typed; may be partial (autocomplete) |
| `focus` | coordinate | no | `{"lat", "lon"}`; usually the current location or map centre. Boosts nearby results. |
| `bbox` | `[min_lon, min_lat, max_lon, max_lat]` | no | hard filter |
| `kinds` | list of string | no | subset of `address`, `street`, `place`, `poi`; default all |
| `limit` | int | no | default 10, max 50 |

Query handling:
1. Lowercase, strip diacritics and punctuation, split on whitespace.
2. Expand street-type abbreviations to an OR group, e.g. `st` -> `(st OR street)`,
   `rd`, `ave`, `blvd`, `dr`, `hwy`, `n/s/e/w`.
3. Every token must match (AND). The **last** token is a prefix match (`tok*`) unless the
   text ends with a space, so results update while typing.
4. Fetch up to 200 FTS candidates, score in Swift, return the top `limit`.

Score (higher is better), all terms in 0..1:
`0.5 * text + 0.3 * near + 0.2 * rank/100`, where `text` is the FTS5 `bm25` value mapped to
0..1 within the candidate set, and `near = 1 / (1 + distance_km / 10)` to `focus` (0.5 when
there is no `focus`). Ties break by shorter `name`, then `id`. Same input, same index, same
order: results are deterministic.

## Response

| Field | Type | Notes |
|---|---|---|
| `results` | list | best first; empty when nothing matches |
| `results[].id` | int | `place.id`; stable only within one index file |
| `results[].kind` | string | `address`, `street`, `place`, `poi` |
| `results[].name` | string | first line to display |
| `results[].context` | string | second line, e.g. `"Durham 27701"` |
| `results[].location` | coordinate | WGS84 degrees; pass straight to a route request as `destination` |
| `results[].distance_m` | number | from `focus`; `null` without `focus` |
| `results[].score` | number | 0..1, for debugging and tests |
| `results[].osm` | string | e.g. `"w123456"` |
| `meta.compute_ms` | number | |
| `meta.index` | object | `region`, `osm_timestamp` from the `meta` table |

A street row is one point on the street (near its middle). Routing to it snaps to the street.

## Errors

The Swift API throws; the JSON form is `{"error": {"code", "message"}}`.

| Code | When |
|---|---|
| `index_missing` | no index file for the region |
| `index_version` | `meta.format` / `meta.version` not supported |
| `invalid_query` | `limit` out of range, malformed `bbox` or `focus` |

Empty or whitespace-only `text` is **not** an error: it returns `results: []`.

## Example

Query:

```json
{"text": "101 w main s", "focus": {"lat": 35.9940, "lon": -78.8986}, "limit": 3}
```

Response:

```json
{
  "results": [
    {"id": 41822, "kind": "address", "name": "101 West Main Street", "context": "Durham 27701",
     "location": {"lat": 35.996412, "lon": -78.901903}, "distance_m": 410.5, "score": 0.91, "osm": "n4433221100"},
    {"id": 90211, "kind": "address", "name": "101 West Main Street", "context": "Carrboro 27510",
     "location": {"lat": 35.910302, "lon": -79.075612}, "distance_m": 18412.0, "score": 0.62, "osm": "w221100334"},
    {"id": 7710, "kind": "street", "name": "West Main Street", "context": "Durham 27701",
     "location": {"lat": 35.997101, "lon": -78.903370}, "distance_m": 520.9, "score": 0.58, "osm": "w40112233"}
  ],
  "meta": {"compute_ms": 6.1, "index": {"region": "north-carolina", "osm_timestamp": "2026-12-14T21:21:00Z"}}
}
```

Numbers and ids in the example are illustrative.
