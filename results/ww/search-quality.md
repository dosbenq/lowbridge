# Search quality: measure, then fix (search 1.4)

**Short answer.** The existing query lists scored 115/116, but on addresses and places drawn from outside the index the shipped
search found the right answer in its top 5 for **29%** of 5,957 queries, and returned nothing at all for two thirds of them.
With this change it finds **91%**, the same on the held-out split (29% before, 91% after). Three causes made up almost all of it:

1. **The data was not there.** OpenStreetMap has about half the street addresses people type in NC, and the Overture merge
   (LB-084) kept only stop and food places. Search 1.4 adds 5.2 million house numbers and 213,000 places of every other category.
2. **One extra word emptied the list.** Every typed word had to be in the name or its "City 27701" line, so `Cary, NC`, any
   address with `nc`, `Ste 105`, or a town the row happened not to name returned "No matches".
3. **There was no reading for a house number that is missing, or for "coffee in raleigh".**

## Method

- `scripts/searchq/make_eval.py` builds 5,957 queries in 28 classes. Ground truth comes from data that the search index was not
  built from at the time of the baseline: street addresses of businesses in Overture Places, address points from the Overture
  addresses theme (National Address Database), Overture places of every category, and Overture locality divisions. Targets are
  weighted to the Triangle (Durham, Raleigh, Chapel Hill, Cary), with far-from-the-user classes from the rest of the state.
- Each query runs through the real Swift ranker (`search-bench INDEX --eval`) as the app calls it: limit 6, focus = the user's
  location, 2 to 12 km from the target (Durham for the far classes, none for `no location fix`).
- A hit is judged by place on the map, not by id (rules in `scripts/searchq/score_eval.py`, fixed before the first run): an address
  needs the house number within 400 m, a place a similar name within 300 m.
- A miss is **not in the index** (no row qualifies), **matcher** (a row qualifies but is not in the first 50 results) or
  **ranking** (in the first 50, not in the first 5).
- 30% of the targets are held out (split by target, so all variants of one address or place are on the same side). Failures were
  read and fixes were chosen on the other 70% only. The held-out split was scored again after latency fixes and the removal of
  brand-only matches; nothing was chosen from its failures. One held-out class is lower after than before (restaurants by name,
  85% to 84%: one query).
- **Before** is main's ranker on the shipped index (`data/lb084`, search 1.3). **After** is this branch on the search 1.4 index.

Classes marked `*` sample from a source that search 1.4 now contains (the address points or Overture Places), so their "after"
says "the data is in and can be found", not "coverage of the world". The unmarked address classes are the independent test of
the address points: their ground truth is business listings, a different source.

## Results

Percent of queries with the right answer first (r@1) and in the top 5 (r@5).

| Class | Example | n | Before r@1 | Before r@5 | After r@1 | After r@5 | Held-out n | Held-out before r@5 | Held-out after r@5 |
|---|---|--:|--:|--:|--:|--:|--:|--:|--:|
| Street address | `1911 Guess Rd` | 140 | 50 | 50 | 90 | **90** | 60 | 57 | **95** |
| Address, still typing | `1911 gue` | 140 | 50 | 52 | 86 | **88** | 60 | 58 | **95** |
| Address, long form | `1911 Guess Road` | 136 | 50 | 50 | 90 | **90** | 58 | 57 | **95** |
| Address + city | `1911 Guess Rd Durham` | 140 | 49 | 49 | 91 | **91** | 60 | 57 | **95** |
| Address, city, state ZIP | `1911 Guess Rd, Durham, NC 27705` | 140 | 0 | 0 | 89 | **89** | 60 | 0 | **93** |
| Address + ZIP | `1911 Guess Rd 27705` | 140 | 46 | 46 | 89 | **89** | 60 | 57 | **93** |
| Address + state, no comma | `1911 Guess Rd nc` | 140 | 0 | 0 | 89 | **90** | 60 | 0 | **95** |
| Address, one typo | `1911 Geuss Rd` | 123 | 26 | 26 | 83 | **84** | 54 | 26 | **93** |
| Address + suite | `... Ste 105` | 75 | 1 | 1 | 92 | **92** | 45 | 4 | **96** |
| Address far from the user | `street, city` | 86 | 26 | 26 | 93 | **93** | 34 | 15 | **100** |
| Home address (NAD) * | `4017 vallonia dr` | 189 | 34 | 34 | 100 | **100** | 61 | 36 | **100** |
| Home address, city, NC * | `4017 Vallonia Drive, Cary, NC` | 189 | 0 | 0 | 100 | **100** | 61 | 0 | **100** |
| Home address far away * | `street city nc` | 112 | 0 | 0 | 100 | **100** | 38 | 0 | **100** |
| House number in no source * | `right street expected` | 110 | 0 | 0 | 98 | **99** | 40 | 0 | **100** |
| Restaurant or cafe by name * | `Sweet Talk Cafe` | 159 | 86 | 87 | 87 | **88** | 61 | 85 | **84** |
| Any other place by name * | `Poplar Place Apartments` | 330 | 13 | 13 | 88 | **89** | 170 | 9 | **86** |
| Place, still typing * | `poplar place apa` | 240 | 31 | 33 | 78 | **86** | 110 | 24 | **84** |
| Place, one typo * | `Heights at LaSalle Apartmments` | 237 | 13 | 14 | 79 | **80** | 107 | 10 | **82** |
| Place + city * | `dream dinners cary` | 249 | 33 | 33 | 88 | **90** | 111 | 19 | **85** |
| Place, city, NC * | `Dream Dinners, Cary, NC` | 249 | 0 | 0 | 88 | **90** | 111 | 0 | **85** |
| Place + city, no location fix * | `Dream Dinners Cary` | 99 | 33 | 33 | 88 | **90** | 51 | 16 | **88** |
| Place far away + city * | `name city` | 145 | 19 | 19 | 86 | **88** | 55 | 22 | **91** |
| Park, university, museum... * | `method community park` | 92 | 32 | 34 | 92 | **96** | 43 | 44 | **93** |
| Town | `hamlet` | 100 | 71 | 95 | 98 | **100** | 50 | 100 | **100** |
| Town, NC | `Hamlet, NC` | 100 | 0 | 0 | 98 | **100** | 50 | 0 | **100** |
| Town, one typo | `hmalet` | 94 | 61 | 78 | 67 | **96** | 49 | 88 | **92** |
| Chain, nearest branch | `food lion` | 116 | 84 | 90 | 84 | **90** | 48 | 81 | **83** |
| Category + city | `coffee in raleigh` | 80 | 19 | 19 | 100 | **100** | 40 | 18 | **100** |
| **All** |  | 4150 | 28 | 29 | 89 | **91** | 1807 | 29 | **91** |

### Why it missed (percent of queries, 70% split), and latency after

| Class | Before: not in the index | matcher | ranking | After: not in the index | matcher | ranking | After p50 ms | p95 ms |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| Street address | 44 | 6 | 1 | 4 | 4 | 1 | 15 | 64 |
| Address, still typing | 44 | 4 | 1 | 4 | 5 | 3 | 10 | 60 |
| Address, long form | 43 | 6 | 1 | 4 | 4 | 1 | 65 | 197 |
| Address + city | 44 | 7 | 0 | 4 | 4 | 0 | 22 | 86 |
| Address, city, state ZIP | 44 | 56 | 0 | 4 | 6 | 0 | 11 | 40 |
| Address + ZIP | 44 | 10 | 0 | 4 | 6 | 0 | 9 | 35 |
| Address + state, no comma | 44 | 56 | 0 | 4 | 6 | 0 | 4 | 32 |
| Address, one typo | 43 | 31 | 0 | 4 | 12 | 0 | 7 | 39 |
| Address + suite | 41 | 57 | 0 | 5 | 3 | 0 | 16 | 93 |
| Address far from the user | 64 | 10 | 0 | 3 | 3 | 0 | 21 | 164 |
| Home address (NAD) * | 50 | 15 | 0 | 0 | 0 | 0 | 3 | 37 |
| Home address, city, NC * | 50 | 50 | 0 | 0 | 0 | 0 | 11 | 61 |
| Home address far away * | 79 | 21 | 0 | 0 | 0 | 0 | 11 | 29 |
| House number in no source * | 6 | 94 | 0 | 0 | 1 | 0 | 7 | 19 |
| Restaurant or cafe by name * | 6 | 8 | 0 | 6 | 6 | 0 | 3 | 52 |
| Any other place by name * | 84 | 2 | 0 | 10 | 1 | 0 | 5 | 64 |
| Place, still typing * | 60 | 5 | 2 | 8 | 4 | 2 | 9 | 272 |
| Place, one typo * | 60 | 26 | 0 | 8 | 11 | 0 | 42 | 122 |
| Place + city * | 59 | 7 | 0 | 8 | 2 | 0 | 37 | 133 |
| Place, city, NC * | 59 | 41 | 0 | 8 | 2 | 0 | 36 | 132 |
| Place + city, no location fix * | 60 | 7 | 0 | 9 | 1 | 0 | 32 | 118 |
| Place far away + city * | 74 | 7 | 0 | 8 | 3 | 0 | 29 | 225 |
| Park, university, museum... * | 51 | 15 | 0 | 1 | 3 | 0 | 17 | 83 |
| Town | 0 | 1 | 4 | 0 | 0 | 0 | 21 | 89 |
| Town, NC | 0 | 100 | 0 | 0 | 0 | 0 | 18 | 105 |
| Town, one typo | 0 | 22 | 0 | 0 | 4 | 0 | 26 | 113 |
| Chain, nearest branch | 6 | 4 | 0 | 6 | 3 | 1 | 12 | 88 |
| Category + city | 0 | 81 | 0 | 0 | 0 | 0 | 33 | 86 |
| **All** | 47 | 24 | 0 | 5 | 4 | 0 | 15 | 110 |

Latency is CPU time per query of a release build on the development Mac (the machine was heavily loaded by other jobs; wall times
are not meaningful). On the same 635 held-out queries run back to back (index build before the last change, which removed
brand-only matches for the added places), main on the old index took 13 ms p50 / 95 ms p95 and this
branch on the new index 22 ms p50 / 129 ms p95. Nothing was measured on an iPhone.

### How much needs the new index

The query-side changes work on the index phones already have; the data changes need the new file. On a third of the held-out
split (635 queries, run on the build before the last latency fix and index rebuild; neither changed recall on the full set):

| | recall@5 |
|---|--:|
| main, shipped index (1.3) | 25% |
| this branch, shipped index (1.3) | 41% |
| this branch, new index (1.4) | 90% |

So an app update alone fixes states, units, towns and "coffee in raleigh", but most of the change arrives with the index.

## What changed

Query side (`app/Search`, any index version):

- State after a comma, country, ZIP+4 and a trailing suite or unit are removed; a state without a comma is dropped when the words
  as typed match nothing.
- A settlement name at the end is read as "where" when no name is exactly what was typed. A stop category before it is a category
  search around that town.
- A query that is exactly a town's name puts the town first.
- A house number that no row has falls back to the street. A row with the right number on a different street no longer ranks first.
- When nothing matched at all, typos in the first two letters are tried.

Data side (`scripts/searchq/add_overture.py`, search 1.4, `docs/interfaces/search.md`):

- **Address points**, packed: one full-text row per street, ZIP and postal city, house numbers and positions in a blob. 6.1 million
  source points become 321,120 rows with 5.2 million house numbers for **+67 MB**; as ordinary rows they would have been several
  hundred MB. In NC the only source is the National Address Database, US public domain. The builder reads only allow-listed
  licences and prints what it skips, because other states have other sources.
  Licence: the records say `LicenseRef-Public-Domain-US`; Overture's attribution page (checked 2026-12-16) lists the NAD under the
  "National Address Database Access and Usage License" and states no attribution requirement. The source is credited in About.
- **Places of every other category** from Overture Places (same freshness and provider rules as LB-084, confidence 0.8), found
  by name only: no stop category, no brand-only match, rank below OSM. CDLA-Permissive-2.0 / Apache-2.0 / CC0 as before; the
  change note in About is updated.

App (`SearchBar.swift`): the index opens when the field is focused, a search for an older keystroke is skipped instead of run
ahead of the newest one, and before the first location fix "near" is the map centre.

The voice trip planner opts out of the town and typo readings (`SearchQuery.readings`), so its exact / fuzzy judgement is unchanged.

## Size

| North Carolina | Search 1.3 | Search 1.4 | Change |
|---|--:|--:|--:|
| On disk | 212.0 MB | 317.5 MB | +105.5 MB |
| Compressed (xz -2) | 50.8 MB | 96.6 MB | +45.8 MB |

(Compressed size measured on the build before the last index rebuild, which is 0.4 MB smaller raw.)

For US-wide shards, budget roughly +11 bytes per source address point on disk and +180 bytes per added place. Two things the shard
work has to do first: `scripts/ww/search_shards.py` copies a fixed list of tables and would drop `addr_street` / `addr_fts`, and
`scripts/ww/clip_index.py` does not clip them. State stripping (`, NC`) is on only when `meta.region` is a state slug such as
`north-carolina`.

## Existing tests and suites

`swift test` in `app/Search`, `app/TripPlanner` and `app/AlongRoute`: all recall assertions pass (restaurants 115/116 on their
usual index, Overture-only 60/60), and the Search and stop suites also pass with `LOWBRIDGE_SEARCH_INDEX` / `LOWBRIDGE_STOP_INDEX`
pointed at a 1.4 file. The two wall-clock latency assertions on the real index (`< 50 ms`, `< 100 ms`, debug build) fail on this
machine under load, and fail the same way on unmodified main; in CPU time the same Durham and stop queries take 20 ms p50 on main
with the 1.3 index and 20 ms p50 on this branch with the 1.4 index (p95 59 and 61 ms). New tests: `SmartSearchTests.swift`, `tests/test_searchq_overture.py`.

Nothing here ran on an iPhone, and the `SearchBar.swift` changes compile but were not exercised in a simulator (simulator access
was not granted in this session).

## Still weak

- 4 to 6% of address queries whose row is in the index still miss the top 50 on the 70% split, 12% with a typo.
- 2% of NAD points have a street with no type word (`512 GORDON`). If OSM does not have the address either, typing `512 gordon st`
  does not find it: the typed `st` has nothing to match. The `*` home-address classes sample only streets with a type word.
- Names people use that are not the name: `rdu` does not put the airport first. The planner has an alias table; search does not.
- A single common word (`duke`) has no notion of how famous a place is. `rank` is by category only.
- Typos that are themselves words (`Bare Boes`), and two typos in one short name.
- Places whose listed name differs from the typed one by more than punctuation (`Slim's Dive Bar`, `... Buffet NC`).
- Intersections (`guess and carver`), plus codes and coordinates were not measured.
- Addresses in neither OSM nor the NAD (about 4% of business addresses here), and places younger than the Overture release.

## Reproduce

```sh
uv run --with duckdb python -I scripts/searchq/fetch_overture.py NC north-carolina data/searchq     # ~5 min, ~100 MB
uv run --with duckdb python -I scripts/searchq/add_overture.py data/lb084/north-carolina.search.sqlite \
    data/searchq/north-carolina.search.sqlite data/searchq/overture_places_north-carolina.parquet \
    data/searchq/overture_addresses_north-carolina.parquet                                          # 10-20 min
uv run --with duckdb python -I scripts/searchq/make_eval.py data/searchq data/searchq/eval_cases.jsonl
(cd app/Search && swift build -c release --product search-bench)
uv run python -I scripts/searchq/score_eval.py app/Search/.build/release/search-bench \
    data/searchq/north-carolina.search.sqlite data/searchq/eval_cases.jsonl data/searchq/eval_after.json
```

## Getting it into the app

- Simulator: `SEARCH=$PWD/data/searchq/north-carolina.search.sqlite app/scripts/sim_data.sh --build`
- A phone: the new file replaces `Documents/regions/north-carolina/north-carolina.search.sqlite`, or ships as the `search` file of
  the next North Carolina region data version. Nothing was published or uploaded by this work.
