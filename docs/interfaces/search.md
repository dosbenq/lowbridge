# On-device search (addresses and places)

**Status: v1.4; US shards added by NAV-4, "Shards" below** (address points and places of every category, additive, below; query handling for house numbers, states, units, towns
and typos needs no new index. LB-084 adds places from Overture Maps Places: the `place.source` column, the `overture_place` table and
`results[].source` / `attribution`, all additive, below. LB-079 changes only the query side: typed names, food words and ranking, below; the index format and every
v1.0-v1.2 file are unchanged. I-168 adds the `tourism` column and the atm, parking and hotel categories; v1.1 is LB-062, stop categories and brands, both additive; a v1.0 index and v1.0 client calls keep working). Contract between the search index builder (Python, `scripts/`), the Swift
module `LowbridgeSearch` and the app. Search runs fully offline on the phone against one
SQLite FTS5 file per region, as prototyped in LB-006 (`scripts/stage0/lb-006/build_fts.py`).

## Index file (`data/<region>.search.sqlite`)

SQLite 3 with FTS5 (ships with iOS). The app opens it read-only.

```sql
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
-- required keys: format='lowbridge-search', version='1', region, osm_timestamp, built_at
-- v1.1 adds version_minor='1', v1.2 version_minor='2', v1.3 version_minor='3' (absent in v1.0 files); `version` stays '1'
-- v1.3 adds overture_release (e.g. '2026-11-18.0'), overture_places (count), overture_license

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

### v1.3: places from Overture Maps Places (LB-084)

A v1.3 file is a v1.2 index plus Overture places that OSM lacks, written by `scripts/lb084/merge_overture.py` (the plan and
numbers: `results/rq/LB-084.md`). Every v1.2 reader reads it: Overture places are ordinary POI rows.

```sql
ALTER TABLE place ADD COLUMN source TEXT NOT NULL DEFAULT 'osm';   -- 'osm' or 'overture'
-- Overture rows: kind 3, osm_type 'o', osm_id = the first 15 hex digits of the GERS id (stable across rebuilds and
-- Overture releases), detail / rank / poi_tag as for OSM POIs (category mapped to OSM tags), context from the nearest
-- OSM addresses (as the builder fills it), else the Overture locality
CREATE TABLE overture_place(id INTEGER PRIMARY KEY,   -- = place.id
  gers_id TEXT NOT NULL,       -- Overture GERS id
  datasets TEXT NOT NULL,      -- providers, ';'-separated: "meta;Foursquare;Overture"
  licenses TEXT NOT NULL,      -- "CDLA-Permissive-2.0;Apache-2.0"
  name TEXT NOT NULL);         -- the Overture name, when place.name took the OSM chain name ("Chipotle Mexican Grill")
```

- **OSM wins.** An Overture place is added only when no OSM POI within 150 m has the same `brand:wikidata` or a similar name,
  no unnamed OSM stop of the same kind ("ATM", "Gas station") is within 75 m, and no OSM POI within 2 km has the very same
  name unless 3+ OSM POIs share it (a local place placed differently by the two sources). Overture records are deduplicated
  against each other the same way first.
- Kept: stop and food categories (not restroom, parking, EV charging or hospital: OSM only), `confidence >= 0.8`,
  `operating_status` open, a provider besides Overture and BrightQuery, a provider update within 2 years of the release,
  no company-registration or person names.
- Chain branches take the name and brand most OSM branches of the chain use (by brand wikidata, or by the chain's name
  words in the same kind of place), so "Chipotle Mexican Grill" is "Chipotle" and branches from both sources rank by distance.
- **Licences.** Overture Places data is CDLA-Permissive-2.0; records from Foursquare are Apache-2.0 with Foursquare's
  NOTICE; records from AllThePlaces are CC0-1.0. The texts ship in the app (`DataLicenses` in `LowbridgeSearch`, About >
  Place data licences), with the credit "Places: © Overture Maps Foundation" in About and on each Overture place.
  Ship a v1.3 index only to an app that shows them (this PR's app or later).
- Readers detect `source` with `pragma_table_info('place')` (`SearchIndex.hasSource`); without it every place is `osm`.

### v1.4: address points and places of every category

A v1.4 file is a v1.3 index plus two things, written by `scripts/searchq/add_overture.py` (numbers: `results/ww/search-quality.md`).
A v1.3 reader opens it: it sees the new places and ignores the address tables.

```sql
-- one row per (street, ZIP, postal city); house numbers and their positions are packed, so only street names are in full-text search
CREATE TABLE addr_street(
  id      INTEGER PRIMARY KEY,
  name    TEXT NOT NULL,     -- "Morehead Avenue"
  context TEXT NOT NULL,     -- "Durham 27701"
  locality TEXT NOT NULL,    -- the municipality, when it is not the postal city; else ""
  lat_e5  INTEGER NOT NULL,  -- south-most latitude of the row's points, 1e-5 degree
  lon_e5  INTEGER NOT NULL,  -- west-most longitude
  points  BLOB NOT NULL);    -- per house number, ascending, three unsigned LEB128 varints:
                             --   number minus the previous number (first: the number), lat_e5 offset, lon_e5 offset
CREATE VIRTUAL TABLE addr_fts USING fts5(name, context, locality, content='addr_street', content_rowid='id',
  tokenize='unicode61 remove_diacritics 2', prefix='2 3');
-- meta: version_minor='4', address_points, address_streets, address_sources
```

- **Source.** Overture Maps addresses theme for the state (the National Address Database in North Carolina, US public domain). The
  builder reads only datasets whose licence is on its allow list and prints what it skipped, for states with other sources.
- **Places.** Overture places outside the stop and food categories, `source = 'overture'`, `detail = 'overture=<basic category>'`,
  `rank` 15, no `poi_tag` row (they are found by name, never by a stop category). A record with no provider besides Overture's own and
  BrightQuery is left out, except a museum, stadium, airport, zoo, aquarium or amusement park of confidence 0.9 or more. `overture_place` has a row for them only when
  Foursquare or AllThePlaces is a provider, which is when the credit line names one.
- Readers detect the address tables by name (`SearchIndex.hasAddressPoints`).
- A result from the address points has `osm` `"a<addr_street.id>/<number>"` (kind `address`), or `"a<addr_street.id>"` (kind `street`)
  when the number is in no source: then `name` is the street and `location` is its closest known house number.

## Shards: search anywhere in the US (NAV-4)

The same v1.4 file, cut into web map tiles, so a phone fetches only the area a query is about.

**The set** (`scripts/ww/us_search.py`, published by `scripts/ww/publish_search.sh` under `<bucket>/search/<version>/`):

| File | Holds |
|---|---|
| `search.pmtiles` | one entry per shard: the xz of a complete `lowbridge-search` 1.4 SQLite file |
| `manifest.json` | `format` `lowbridge-search-shards`, `format_major` 1, and per shard `z`, `x`, `y`, `size`, `sha256` (stored bytes), `raw`, `raw_sha256` (unpacked file), `states`, counts |
| `LICENSES.txt` | licence texts and notices of every source |

- Zoom 8 tiles; a tile whose file is over 16 MB is split into its four children, down to zoom 13. The set is a partition: no shard lies in another.
- `place.id` and `addr_street.id` are unique in the whole set, so results of several shards merge by id. They change with every version.
- `meta` adds `states` (region ids with rows in the shard, most rows first) and `shard_zoom`, `shard_x`, `shard_y`. `region` is the first state.
- A version never changes once published. A reader checks both hashes, and rejects another `format_major`.

**Adding what a newer builder lists** to a published set (`scripts/ww/patch_search.py`; the commands are at the top of the file): the
places are read from a planet extract and Overture, compared with every row of the set, and only the shards that gain or lose a row are
rewritten. An Overture row of the same name as an added place is dropped (within 150 m, or 400 m for a name that is not a chain's, or
anywhere inside the ground the place covers, or 3 km for an airport). New ids follow the set's largest. A rewritten shard's `meta` and
the manifest have `patched_from`; the manifest's `patch` holds the counts.

**The bundled place list** (`us-places.sqlite` in the package, made by `scripts/ww/build_gazetteer.py` from the same data):

```sql
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);      -- format='lowbridge-gazetteer', version='1', osm_timestamp, attribution
CREATE TABLE town(key TEXT NOT NULL, n INTEGER NOT NULL,  -- key: lowercase words, no diacritics or apostrophes, saint/mount/fort as st/mt/ft
  name TEXT NOT NULL,                                     -- '' when it is the key with capitals
  state TEXT NOT NULL,                                    -- 'TX'
  kind INTEGER NOT NULL,                                  -- 0 state, 1 city, 2 town, 3 village, 4 hamlet, 5 suburb, 6 ZIP, 7 postal city that is no OSM settlement
  lat_e4 INTEGER NOT NULL, lon_e4 INTEGER NOT NULL,
  size INTEGER NOT NULL,                                  -- addresses whose postal city it is (stands in for population)
  radius_km INTEGER NOT NULL,                             -- holds 90% of them
  PRIMARY KEY(key, n)) WITHOUT ROWID;
```

**Swift API** (`LowbridgeSearch`; the app's one entry point is `PlaceFinder`):

| Call | Gives |
|---|---|
| `PlaceFinder(archive:addresses:gazetteer:)` | thread-safe; `addresses` is below; `archive` is a `ShardArchive` (`LowbridgeRegions`: version, disk cache, byte source) or nil |
| `setInstalled(path:)` | the installed region's whole index: used where the user is in that region, with nothing fetched. nil closes it |
| `search(_ q:update:) -> Answer` | `results`, `isComplete` (false: some shards could not be fetched), `isLayerMissing` (the server has no search data: only the place list and an installed region were searched), `shards`, `fetched`. `update` gets what the phone already has while the rest is fetched |
| `address(at:withinM:) -> SearchResult?` | reverse lookup: the nearest door (150 m by default) |
| `index(around:km:maxShards:) -> SearchIndex` | an index over the shards around some points, for along-route stops and the trip planner |
| `places(in:focus:) -> [Coordinate]` | the towns named in some texts |
| `ShardArchive.shards(minLat:minLon:maxLat:maxLon:)`, `pin(_:)`, `unpin(_:)` | which shards a saved area needs with their sizes, and keeping them outside the cache limit |
| `Gazetteer.bundled`, `named(_:state:)`, `nearest(to:)` | the place list itself |
| `SearchIndex(parts:)` | several files ranked together, exactly like one |

How a query is answered: the shards within 25 km of `focus` are searched as one index (60 km when they give nothing). When the text ends with a
place elsewhere (a ZIP, a town with a state, "in <town>", or a town of 3,000 addresses or more), the words before it are searched around that town as
if the user were there; `distance_m` stays measured from `focus`. A town is not looked for when what was typed is already the name of a place near the
user. A query that is a town, a state or a ZIP puts it first, from the bundled list, with no connection.

Results from the place list have `kind` `place`, `osm` `"g<n>"`, an `id` with bit 60 set, and the state's name (or "State") as `context`.

## Parks (the Walk tile)

`PlaceFinder.parks(near:withinM:limit:)` lists named places of kind `poi` whose `place.detail` is `leisure=park`, `leisure=garden`,
`leisure=nature_reserve`, `leisure=dog_park`, or an Overture park or garden category (`SearchIndex.parkDetails`), nearest first. No new
data: it reads the installed region's index or the shards around the point. Parking, RV and business parks are left out by name, and one
park listed twice (the same name within 600 m) is listed once, the OpenStreetMap entry first. When there
are more than `limit`, names that say park, gardens, preserve, reserve, greenway, commons or forest are kept first, so the small
beds and lawns inside a big park do not crowd out its neighbours; within that, OpenStreetMap entries go before Overture ones. It returns nil when no search data for the
point could be had. A park mapped in OpenStreetMap as a relation is in an index built after 29 December 2026, and in the set the
app reads, `us-20261229-v1`.

## Address layers (NAV-4)

House numbers from sources that are not in the search shards. **Each source is a file of its own**, looked up next to the shards and never merged into them, so
one can be dropped without rebuilding or publishing anything else. Search works the same without them, with fewer doors.

- The catalogue is `address-sources.json` in the package: per source `n`, `id` (Overture's dataset name), `slug`, `name`, `state`, `credit`, `licence`, `link`, `notice`,
  and `left_out` with a reason for each source that is not used. The files and the app's licence screen are both made from it. `n` fixes the source's ids
  (`addr_street.id` from 6,000,000 + `n` * 600,000), so new sources go at the end. A published id must stay under 2^26.
- `scripts/ww/address_layers.py` makes `<slug>-<first 8 of the sha256>.pmtiles`: shards as above that hold only `addr_street` rows. Their `meta` has `address_source`, `attribution`, `license`, `license_url` and `notice`.
- Published under `<bucket>/addresses/<version>/`: the files, `LICENSES.txt`, and `manifest.json` (`format` `lowbridge-address-layers`, `format_major` 1, `sources`: the catalogue's
  fields and `file`, `size`, `sha256`, `address_points`, `shards` as in the search manifest).
- To drop a source: set `"off": true` in the catalogue, run `manifest`, publish the manifest (and the other files) under a new version. On one phone: the setting `addressSourcesOff`, a list of slugs.
- An address from a layer has `attribution`, its source's credit line.
- Swift: `AddressLayers(version:cache:off:source:)` in `LowbridgeRegions`, given to `PlaceFinder(archive:addresses:)`; `AddressSource.all` for the licence screen.

## Query

| Field | Type | Req. | Notes |
|---|---|---|---|
| `text` | string | yes | what the user typed; may be partial (autocomplete) |
| `focus` | coordinate | no | `{"lat", "lon"}`; usually the current location or map centre. Boosts nearby results. |
| `bbox` | `[min_lon, min_lat, max_lon, max_lat]` | no | hard filter |
| `kinds` | list of string | no | subset of `address`, `street`, `place`, `poi`; default all |
| `limit` | int | no | default 10, max 50 |
| `category` | string | no | v1.1. A stop category id (below). When set, `text` is ignored for matching. |
| `readings` | bool | no | v1.4. Default true. `false` turns off the readings of the words as a town name, a category in a town and a loose typo ("Around the name", below); the voice trip planner sets it. |

Query handling:
1. Lowercase, strip diacritics and punctuation, split on whitespace. Apostrophes (straight or curly) do not split a word.
2. Expand street-type abbreviations to an OR group, e.g. `st` -> `(st OR street)`,
   `rd`, `ave`, `blvd`, `dr`, `hwy`, `n/s/e/w`.
3. Every token must match (AND). The **last** token is a prefix match (`tok*`) unless the
   text ends with a space, so results update while typing.
4. Fetch up to 200 FTS candidates, score in Swift, return the top `limit`.

### Typed names (LB-079)

The index splits names at apostrophes and hyphens ("Wendy's" is `wendy s`, "Chick-fil-A" is `chick fil a`), and people type
them without ("wendys"), joined ("cookout", "chickfila"), split ("mc donalds") or with a typo ("chipolte"). On the query side:

- A word typed with an apostrophe matches its joined form or its pieces in a row (`mcdonald's` -> `"mcdonalds"* OR "mcdonald s"`);
  a word of 3+ letters ending in `s` typed without one also matches `"<stem> s"` (`wendys` -> `"wendys"* OR "wendy s"`). A
  1-letter piece is never a prefix term (`s*` would scan every term starting with s).
- "and" is left out when there are other words: names spell it "&", which the tokenizer drops ("noodles and company").
- When the words as typed match nothing, or fewer than 20 places and none within 25 km of `focus`, other readings are
  searched too, in names only, built from the index's own terms (an `fts5vocab` table in the connection's `temp` schema; the
  file stays read-only): adjacent words joined; a 2-3 letter word as initials ("pf changs" -> `"p f" changs`); a word split
  into 2 or 3 terms in a row (the 2 splits whose rarest piece is most used); a word that is no term replaced by the 2 most
  used terms with the same first two letters one edit away (two from 8 letters; adjacent swaps count as one edit; for the
  word being typed, a term that starts one edit away); and the name without trailing words that describe it, category words
  or grill / kitchen / express / restaurant / cafe / eatery / company / co ("popeyes chicken", "chipotle mexican grill").
  That last reading leaves typed words out, so its text score is multiplied by 0.6.
- A POI whose name is the query also brings the other branches of its `brand` when the brand's words differ from the query
  and one starts with the other ("dunkin donuts" also finds the nearer branches named "Dunkin'"; a post office named
  "Greensboro" brings no post offices); they count as full text matches.
- Places with the same name (ignoring case and apostrophes) get the same text score, the best of theirs, so distance alone
  orders the branches of a chain.

### Around the name: numbers, states, units, towns (search quality)

On the query side, for every index version (`SmartSearch.swift`):

- A trailing unit after a house number ("Ste 105", "#4", "Apt B"), a trailing country, and the region's own state after a comma
  (", NC", ", North Carolina") are removed. Without a comma the state is removed only when the words as typed match nothing.
- A query that starts with a house number also searches `addr_fts` with the other words (with one-typo corrections from the street
  names, without trailing words, and without a direction word the list does not have) and looks the number up in the matching streets.
  Doors with the number come first, nearest first. With no such door, or only doors over 60 km away, the street comes first.
- A query that is exactly the name of a city, town, village, suburb or hamlet puts that place first.
- When no name is what was typed, a settlement name at the end is read as "where": "sweet talk cafe apex" searches "sweet talk cafe"
  around Apex, whatever town the place's own `context` names. A stop category before it is a category search around the town:
  "coffee in raleigh", "pharmacy cary". `distance_m` stays measured from `focus`.
- When nothing at all matched, words are retried one edit away without requiring the same first two letters ("hmalet").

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

`mall` is a search-only category too (`shop=mall`: "mall", "shopping mall", "shopping center"). A plain "mall" first lists up to
four malls from the bundled places within 40 km (`Landmarks.malls`): those have their own Wikidata or Wikipedia entry, which is the
only sign of which mall is the big one. The category's nearest malls follow, one of a name.

"airport" is not a category, because the search data has no tag to find airports by: `PlaceFinder` lists up to six from the bundled
places (`Landmarks.airports`) within 250 km, above the other results. One with flights counts at its true distance: three or more
boarding gates mapped in OpenStreetMap (`airport-gates.tsv`, `scripts/landmarks/airport_gates.py`). The others count as farther:
twice for "International" in the name or one or two gates, 2.5 times for "Regional", 3 times otherwise, 4 times for a municipal,
executive or little-known field; past 80 km every further km counts three times. Military fields and seaplane bases are left out.

Food words (LB-079): kinds of food are search-only categories, `StopCategories.food` (thai, chinese, mexican, japanese,
sushi, ramen, indian, italian, bbq, burger, sandwich, chicken, seafood, breakfast, bagel, steak, vietnamese, korean,
mediterranean, bubble_tea, hot_dog, smoothie). They are not in `StopCategories.all`, the trip planner's closed list (trip_request.md), but
`resolve` and `category(id:)` know them. A place is in one when it is a food place with a listed cuisine **or** whose name has
one of the category's name words ("M Sushi", "Thai Cafe" without a `cuisine` tag). A one-word plural ("burgers",
"restaurants", "sandwiches") resolves like the singular, and a generic word after a kind of food ("thai food", "mexican
restaurant", "pizza place") is dropped. "burger" and "burgers" moved from `fast_food` to `burger`, "breakfast" from
`restaurant` to `breakfast`.

Brands need no vocabulary: the brand name is matched like a name, in `place.name` and in `brand_fts`, so "Shell"
finds a station named "Family Fare" tagged `brand=Shell`. A brand-only match counts as a full text match. Two
refinements apply to all text queries: a name that equals the query words counts as a full text match (bm25
also counts the context column, so equal names scored differently; LB-079: also when the last word is still being typed,
"chipot" -> "Chipotle", ignoring apostrophes, "mcdonald" -> "McDonald's", "and", and street-type abbreviations, "500 w main
st" -> "500 West Main Street", or, for one typed word, ignoring spaces, "cookout" -> "Cook Out"), and when the name-only matches fill the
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
| `results[].source` | string | v1.3. `osm`, or `overture` for a place from Overture Maps Places; `osm` for older indexes |
| `results[].attribution` | string or null | v1.3. Credit to show with an Overture place, e.g. `"Place data: Overture Maps Foundation, Foursquare"` (Foursquare / AllThePlaces named when they are among its providers); `null` for OSM places |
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
| `invalid_query` | SQLite failed while reading results (LB-079; it used to end the list early and look like no matches) |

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

## Places mapped as relations, and airports

Large places are often one OpenStreetMap relation: a museum, a stadium, a campus, a big park. `scripts/build_search_index.py` reads
them (`scripts/osm_relations.py`: the label node, else the middle of the largest outer way), as `osm_type` `r`. It also indexes
airports (`aeroway=aerodrome`) and national parks (`boundary=national_park`), and gives a POI with its own `wikidata` or `wikipedia`
tag `rank` 55 or more, unless it is one branch of a chain (it has a `brand`), which would put it before nearer branches. An airport
or national park drawn as a way has its point in the middle of its ground. An airfield with no IATA, ICAO or three-character FAA
code is not raised, and is left out when it is private.

A place is listed once. When a node or way of the same name and kind of thing lies inside a relation or within 500 m of its point
(a museum's grounds around its building, a preserve's outline and its label node), that row stays, with the higher `rank` of the two,
and the relation is left out; so is a second relation of the same place. Park, nature reserve and national park count as one kind.

The set `us-20261217-v1` was built before this and has none of them; `us-20261229-v1` is that set with them added
(`scripts/ww/patch_search.py`, below).

## Well-known places (`landmarks.tsv`)

A table bundled with the app (`app/Search/Sources/LowbridgeSearch/landmarks.tsv`, 1.9 MB; OpenStreetMap, ODbL), made by
`scripts/landmarks/build_landmarks.py` from the US places that have their own Wikidata or Wikipedia entry, and buildings at least
150 m tall with a Wikidata entry and three translated names (Willis Tower is only an office building in the search data). `PlaceFinder`
searches it with every typed query (category searches only as under "Stop categories" for malls), with or without a connection
(`Landmarks.swift`):

- A place is matched by its name or another name (short, alternative, official, old, English, IATA code), with the town optionally after it.
- A place plainly meant (the whole name, "Art Institute" of Chicago, "Logan Airport") goes above everything except what has exactly the
  typed name and scores higher, so the parking lot and the luggage store named after it follow it. A name half typed or one word of it
  is placed by score only, and so is a place more than 100 km away unless its whole name was typed. Churches, libraries and
  town halls share their names and are always placed by score. A place far away stays below what is near with exactly the typed name.
- The search data's copy of the same place replaces the table's (it has the place's tags). Other entries of that name at the same spot,
  and Overture entries of that name within 60 km of a place plainly meant, are left out.

The table is read on a background thread from the moment the finder is made, so opening search does not wait for it. A search typed
before it is read first shows (through `update`) what the phone already has, then answers with the table once it is there.

## Chargers (`ev-chargers.tsv`)

The index has a charger's name and place only. Plugs, speed and access come from a table bundled with the app
(`app/Search/Sources/LowbridgeSearch/ev-chargers.tsv`, 218 KB; OpenStreetMap, ODbL), keyed by `osm` id and rebuilt with
`scripts/ev/build_chargers.py`. A charger tagged private (or `no`, `employees`, `permit`) is left out of category and along-route
results; a search by name still finds it. The app shows only what is tagged and never says a charger is free, working or available.
