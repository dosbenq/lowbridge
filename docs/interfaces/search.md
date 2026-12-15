# On-device search (addresses and places)

**Status: v1.2** (I-168 adds the `tourism` column and the atm, parking and hotel categories; v1.1 is LB-062, stop categories and brands, both additive; a v1.0 index and v1.0 client calls keep working). Contract between the search index builder (Python, `scripts/`), the Swift
module `LowbridgeSearch` and the app. Search runs fully offline on the phone against one
SQLite FTS5 file per region, as prototyped in LB-006 (`scripts/stage0/lb-006/build_fts.py`).

## Index file (`data/<region>.search.sqlite`)

SQLite 3 with FTS5 (ships with iOS). The app opens it read-only.

```sql
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
-- required keys: format='lowbridge-search', version='1', region, osm_timestamp, built_at
-- v1.1 adds version_minor='1', v1.2 version_minor='2' (absent in v1.0 files); `version` stays '1'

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

### v1.1 tables (LB-062)

```sql
-- raw OSM tags of POIs (kind 3), keyed by place.id; one row per POI that has any of the five tags
CREATE TABLE poi_tag(
  id INTEGER PRIMARY KEY,          -- = place.id
  amenity TEXT NOT NULL, shop TEXT NOT NULL,   -- "" when absent
  cuisine TEXT NOT NULL,           -- semicolon list as tagged: "american;coffee_shop"
  brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL,
  tourism TEXT NOT NULL);          -- v1.2: "hotel", "motel", "guest_house", ...; absent column in v1.1 files
CREATE INDEX poi_tag_amenity ON poi_tag(amenity);
CREATE INDEX poi_tag_shop ON poi_tag(shop);
CREATE INDEX poi_tag_tourism ON poi_tag(tourism);   -- v1.2
-- brand words the name does not contain (name "Family Fare", brand "Shell"); contentless, rowid = place.id
CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
```

`place.detail` is unchanged (first of amenity, tourism, healthcare, shop, ... as before); the new tables keep every
tag. Readers must treat a missing `poi_tag` / `brand_fts` as "no tags" and fall back to name search.
Unnamed POIs are indexed when they are useful stops: the name is the `brand`, else the `operator`, else a label
(`amenity=fuel` "Gas station", `charging_station` "EV charging station", `toilets` "Restroom", `atm` "ATM", and
`parking` "Parking" unless its `access` is private, no, customers, permit or delivery, v1.2); any other unnamed POI
with a `brand` is named after it.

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
| `category` | string | no | v1.1. A stop category id (below). When set, `text` is ignored for matching. |

Query handling:
1. Lowercase, strip diacritics and punctuation, split on whitespace.
2. Expand street-type abbreviations to an OR group, e.g. `st` -> `(st OR street)`,
   `rd`, `ave`, `blvd`, `dr`, `hwy`, `n/s/e/w`.
3. Every token must match (AND). The **last** token is a prefix match (`tok*`) unless the
   text ends with a space, so results update while typing.
4. Fetch up to 200 FTS candidates, score in Swift, return the top `limit`.

### Stop categories and brands (v1.1)

`text` that is **exactly** a category phrase is a category query: "fuel", "gas station", "coffee", "pharmacy",
"EV charging", "restroom", "pizza", ... Filler is dropped first ("nearest", "stop for", "near me", "nearby"). Matching
is on the whole phrase, so "durham station", "coffee house road" or "starbucks" are never categories. The vocabulary
(user words -> OSM tags) is one table, `StopCategories.all` in `app/Search/Sources/LowbridgeSearch/StopCategories.swift`;
the voice trip planner calls `StopCategories.resolve(_:)` on a spoken stop and passes the id back as `category`.
A place is in a category when its `amenity` or `shop` is listed, or it is a food place (`restaurant`, `fast_food`,
`cafe`, `ice_cream`, `food_court`, `bar`, `pub`) whose `cuisine` list contains a listed cuisine (coffee = `amenity=cafe`
or `shop=coffee` or `cuisine=coffee_shop`; pharmacy = `amenity=pharmacy` or `shop=chemist`; fuel = `amenity=fuel`;
EV charging = `amenity=charging_station`; atm = `amenity=atm`; parking = `amenity=parking`; hotel = `tourism` hotel, motel
or guest_house, v1.2). A v1.1 file has no `tourism` column, so "hotel" falls back to a text search there.

Category results are **nearest first** (by `distance_m`; without `focus`, by name), found by a SQL scan of `poi_tag`
in a growing box around `focus`, so the nearest hit is never cut off. `bbox` and `limit` apply; `kinds` without
`poi` disables the category. If fewer than `limit` places match, ordinary text results fill the list. Without a
`poi_tag` table the text is searched as plain words (v1.0 behaviour).

Brands need no vocabulary: the brand name is matched like a name, in `place.name` and in `brand_fts`, so "Shell"
finds a station named "Family Fare" tagged `brand=Shell`. A brand-only match counts as a full text match. Two
refinements apply to all text queries: a name that equals the query words counts as a full text match (bm25
also counts the context column, so equal names scored differently), and when the name-only matches fill the
200 candidates and there is a `focus`, the 200 nearest name matches are added to the candidates.

Score (higher is better), all terms in 0..1:
`0.5 * text + 0.3 * near + 0.2 * rank/100`, where `text` is the FTS5 `bm25` value mapped to
0..1 within the candidate set, and `near = 1 / (1 + distance_km / 10)` to `focus` (0.5 when
there is no `focus`). Ties break by shorter `name`, then `id`. Same input, same index, same
order: results are deterministic.

### All places in a box (v1.1, LB-063)

`SearchIndex.places(matching:)` takes the same `SearchQuery` (`text` or `category`, `kinds`) but requires `bbox`, allows `limit` up to
2000 (default 500), and returns every match inside the box instead of the nearest few: for callers that rank places themselves,
such as stops along a route ([along_route.md](along_route.md)). Ordering is by distance to `focus` when given, else by name.
Text queries still look at the best 200 text matches in the box. `search` is unchanged (limit 50).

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
| `results[].category` | string or null | v1.1. Category id when the result came from a category query, else `null` |
| `results[].poi` | object or null | v1.1. `{amenity, shop, cuisine, brand, brand_wikidata, tourism}` (each string or `null`) for POIs of an index with `poi_tag`, else `null` |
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

Category query (v1.1): `{"text": "gas station", "focus": {"lat": 35.9940, "lon": -78.8986}, "limit": 1}` returns
the nearest `amenity=fuel` place with `"category": "fuel"` and `"poi": {"amenity": "fuel", "shop": "convenience",
"cuisine": null, "brand": "BP", "brand_wikidata": "Q152057"}`.

Numbers and ids in the example are illustrative.
