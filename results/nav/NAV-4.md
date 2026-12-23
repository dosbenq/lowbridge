# NAV-4: search anywhere in the US (US-06 data, US-17 client; #297, #298)

**Search works in all 50 states and DC, from pieces fetched as needed.** The set is published as `search/us-20261217-v1` and the app's search code was run
against the public address. Outside North Carolina the right answer is in the first five for **83.7%** of queries, just short of the 85% target:
names 92%, addresses 75%, because some states have no address list we may use. North Carolina did not get worse.

## What existed, and what this adds

The data was already built on this Mac by an earlier thread (17 December): all 50 states and DC as search 1.4 rows, cut into 2,414 shards. It had
not been packed, checked as a whole or uploaded (the likely addresses in the bucket gave 404 on 22 December). It was reused as it was; nothing was rebuilt. This story adds the packed file and a checker, a place list, the client and the evaluation.

| Piece | Where |
|---|---|
| Builder, packer, publisher of the shards (from the earlier thread) | `scripts/ww/us_search.py`, `publish_search.sh` |
| Checker of a packed set | `scripts/ww/verify_search_pack.py` |
| Bundled place list: 51 states, every city, town and village, 33,605 ZIPs | `scripts/ww/build_gazetteer.py`, `us-places.sqlite` |
| Shard reader over the tiles' PMTiles reader and disk cache; pinning for saved areas | `app/Regions` `ShardArchive` |
| One ranker over several files; reverse lookup | `app/Search` `SearchIndex`, `SearchPart` |
| Which shards a query needs, fetching, near and far answers | `app/Search` `PlaceFinder`, `Gazetteer` |
| Category chips, distances, "Search this area", results from the phone while the rest is fetched | `SearchBar.swift` |
| Contract | `docs/interfaces/search.md`, "Shards" |

## The data

| | |
|---|--:|
| Shards | 2,414 (zoom 8: 882, 9: 387, 10: 418, 11: 442, 12: 261, 13: 24) |
| Places / address points | 55,960,385 (36.9 M of them OSM addresses, 6.9 M Overture places) / 75,029,636 |
| `search.pmtiles` | 2,055,134,971 bytes (10.34 GB unpacked) |
| `manifest.json` / `LICENSES.txt` | 666,897 / 21,422 bytes |
| One shard, xz: median, p95, largest | 0.63, 2.54, 4.53 MB |
| One shard, unpacked: median, p95, largest | 3.0, 13.0, 16.0 MB |
| Bundled place list | 68,493 rows, 2.68 MB |

Checker: every shard read back through the PMTiles index, both hashes compared, each file opened and `quick_check`ed, row counts compared with the
manifest, ids and tiles checked for overlap: **2,414 shards, 0 problems**.

What a phone fetches for a new area (from the manifest, xz):

| Around | first (8 km) | all (25 km) |
|---|--:|--:|
| Seattle | 8 shards, 7.2 MB | 20, 22.7 MB |
| Austin | 6, 8.1 MB | 15, 18.8 MB |
| Manhattan | 12, 16.2 MB | 44, 48.9 MB |
| Los Angeles | 4, 9.2 MB | 13, 20.8 MB |
| Durham NC | 3, 7.1 MB | 8, 14.2 MB |
| Fargo ND | 1, 1.5 MB | 3, 2.1 MB |
| Moab UT | 1, 0.3 MB | 2, 0.4 MB |

**Cost.** 2.06 GB is more than the 0.5 to 1.5 GB planned. At R2's $0.015 per GB-month that is $0.031 a month. The bucket went
from 10.83 to 12.88 GB, so $0.04 a month in all beyond the 10 GB free tier. R2 has no
egress charge; reads are one request per shard plus a few per phone and version. If it must shrink, a first candidate is OSM address rows whose door is also in the address points (not measured).

**Address coverage is uneven.** The builder reads only address lists whose licence is public domain or CC0. Colorado, Hawaii, Massachusetts, Michigan,
Mississippi, Nevada, New Hampshire and Oregon have no such list, and Florida (38,045), Minnesota (50,549), Idaho (80,937) and South Dakota (81,310)
nearly none: there, only addresses in OpenStreetMap are found. Georgia is thin (120,410). What other lists allow is below.

## Quality

`scripts/searchq/make_us_eval.py` makes the queries (addresses with and without the city, business names, typos, half-typed names, and the same from
another part of the country); `score_eval.py` judges them, run through `PlaceFinder` over the packed file. Right in the first five results, percent:

| Run | Queries | Cities | Top 5 | Note |
|---|--:|---|--:|---|
| 1 | 4,424 | Austin, Columbus, Seattle, Brooklyn, Fresno, Denver, Tampa | **78.5** | a business name counted only at the very branch that was drawn |
| 2, clean | 2,787 | Chicago, Phoenix, Philadelphia, Nashville, Atlanta, Detroit, Minneapolis | **83.7** | cities named before any result was seen; same-name rule |
| 1 again, after fixes | 4,424 | as run 1 | 85.0 | not clean: its failures led to the fixes; same-name rule |

**The rule changed between the runs, so 78.5 and 83.7 are not directly comparable.** In run 1, "Starbucks" was wrong when it gave a nearer Starbucks than the one drawn. The
same-name rule also accepts a place with exactly that name no farther from the user than the drawn one (for a user in another state: in the same city),
as the North Carolina set does for brands. Classes the rule does not touch show the fixes alone: on run 1's cities, addresses with the city went from 72.1 to 81.6.

Run 2 by city:

| City | All | Addresses | Names |
|---|--:|--:|--:|
| Nashville TN | 94.0 | 95.6 | 94.3 |
| Phoenix AZ | 91.2 | 89.4 | 92.9 |
| Chicago IL | 87.4 | 85.0 | 89.3 |
| Philadelphia PA | 87.2 | 80.0 | 95.0 |
| Atlanta GA | 81.2 | 72.2 | 90.7 |
| Minneapolis MN | 78.9 | 63.3 | 93.6 |
| Detroit MI | 66.2 | 40.0 | 91.4 |
| **All** | **83.7** | **75.1** | **92.4** |

A missing house number gives its street. The drawn businesses come from the same Overture release as the index, so the name scores say "can be found", not how
complete the places are; the address scores do test coverage. In run 1, 98 to 100% of 40 big cities, 100% of 20 ZIPs and 97% of 33 sights were found (positions written by hand).

What run 1 led to: the town named in an address decides between doors (New York's rows often have a ZIP and no city), a name with a word the data
does not have still finds the place, more street abbreviations and floors, and big cities in states with few addresses rank as big.

**North Carolina** (the 5,957 queries of `results/ww/search-quality.md`), top 5:

| | dev | held out |
|---|--:|--:|
| Before | 91.1 | 91.2 |
| Now, the same index file | 91.7 | 92.5 |
| Now, as the app searches with the region installed | 91.8 | 92.6 |
| Now, from the shards, nothing installed | 89.2 | 89.5 |

From the shards a name typed without its town has the whole country as candidates, so places far away in the state are found less often (79.5 against 91.0 for that class) and
a small town can lose to a larger namesake (91.3 against 100). Misspelled towns were 4.9 against 95.1; the place list now corrects one wrong letter, which gives 69.2 for that class. The table is from before that change

Before the ranking fixes, the search over several files gave the very same results as the old code for all 5,957 queries on one file.

## Latency

`search-bench <pack> --ask`, Seattle user, 20 warm runs of each query, wall time on the Mac (M-series, 10 cores) with the CPUs 72% idle before and after. First run: the shards are
read from the local pack and unpacked, no network.

| Query | First run | Warm, median | Warm, slowest |
|---|--:|--:|--:|
| Space Needle | 126 ms | 3 ms | 5 ms |
| 1600 Pennsylvania Ave Washington DC | 144 ms | 2 ms | 2 ms |
| coffee in austin | 132 ms | 2 ms | 2 ms |
| 801 Broadway Seattle | 236 ms | 6 ms | 9 ms |
| starbucks | 7 ms | 4 ms | 6 ms |

The target is 300 ms warm. With the Mac loaded by other jobs the same medians were up to 557 ms. Over the public address with an empty cache, on the loaded Mac, the three queries of the story took 2.4 to 2.7 s.

## Address licences for the next data version

This set reads only address lists tagged public domain, CC0 or PDDL (`LICENCES` in `scripts/searchq/add_overture.py`). The terms of the others were read
on 22 December 2026, on the publishers' own pages where they opened. This is what the texts say, not a legal opinion. "Item" is
`https://www.arcgis.com/sharing/rest/content/items/<id>?f=json`. [Overture's attribution page](https://docs.overturemaps.org/attribution/) does not define its "Proprietary", "FL-Law" and "CA-Law" tags.

| Source | What the publisher's text allows | Read at | Next version |
|---|---|---|---|
| Massachusetts, statewide | anyone may use it; credit MassGIS, Commonwealth of Massachusetts EOTSS | item c33281538f854507a90351760c3468fc | in, with credit |
| Oregon, statewide | use without a written agreement, commercial use included; no express sentence on redistribution | item 36a8e51b74cf4053ae2273f95006fc61, geohub.oregon.gov terms of use | in |
| Minnesota, 60 counties | any purpose; redistributors choose the notices | [MnGeo disclaimer](https://mn.gov/mngeo/gis-data-and-maps/disclaimer.jsp) (the dataset's own licence field is blank) | in |
| Mississippi, statewide east and west | no restrictions on data MARIS distributes | [MARIS disclaimer](https://maris.mississippi.edu/HTML/DATA/data_Cadastral/DataDisclaimer_2026.pdf) (written for the 2026 parcels) | in |
| Oakland County MI | copy, modify, distribute for any lawful purpose; indemnity | item 32a0c4826b8f44bd9a33712320626ef3 | in |
| Miami-Dade FL | county memo: portal data is public domain unless noted | item 2b91577ca9fb44a289b6d74ec884fd5b | in |
| Carson City NV | use with credit, a disclaimer and a notice when modified | item 9664c726767d4c16a86c919477c996c8 | in, with notices |
| Hillsborough FL (Tampa), DeKalb GA, Clarke GA | CC BY 4.0, confirmed | items 7ad3f1a08f634f859d649b59b3304d93, 4e2dcd52f44945ba8ee47bdd49a25391, 63ac622f811944588fb87371542e2979 | out: not confirmed that it combines with OSM data |
| Other Florida counties sampled (Broward, Pinellas, Lee, Orange, Palm Beach, Duval, Sarasota, Leon, Volusia) | a disclaimer or nothing. The public domain tag rests on a court ruling ([Microdecisions v. Skinner](https://caselaw.findlaw.com/fl-district-court-of-appeal/1081203.html)), not on the county's terms | county items | **in, by the owner's decision of 22 December 2026**, each county separable and credited |
| Muskegon MI | limited, revocable; altering the data is reserved to the county | [agreement](https://maps.muskegoncountygis.com/open_data/documents/MCGIS_Data_Download_Use_Agreement.pdf) | out |
| Ada County ID | tagged CC BY, but the publisher forbids redistribution | item 6cc3944bf0e64947b9c7e13cce0a5a91 | out |
| Manatee FL | tagged CC BY, the publisher's licence field is empty | item eafda1066bb34b99a341a6dc535e8433 | out |
| Colorado; Kent and Allegan MI; Mississippi county lists | no grant found, or the page did not open | item b6e244650e7c472ba53667f19ee01181 (Colorado) | out until the publisher answers |
| Hawaii, New Hampshire | no statewide address list found with a clear grant | | out |

On CC BY 4.0: the OpenStreetMap Foundation calls it [incompatible without a waiver](https://osmfoundation.org/wiki/Licence/Licence_Compatibility), for attribution and
for technical restrictions. That guidance is about adding data to OSM. It does not say what holds for a database of our own, so the point is open. Written permission from the three counties would settle it.

So the next version can add Florida (without Hillsborough and Manatee), Massachusetts, Oregon, Minnesota, Mississippi, Oakland County and Carson City. It does not help
Tampa, Denver, Hawaii or New Hampshire. It will be a layer of files of its own, one source at a time removable, and is not part of this change.

## Tests

Run on the commit of the pull request, after the rebase onto main (`e009dbf`):

| | |
|---|---|
| App, Release, iOS Simulator | builds |
| `app/Search` | 69 pass, with the real-index query and timing tests |
| `app/Regions`, `app/AlongRoute`, `app/TripPlanner` | pass (TripPlanner: 1 skipped, needs a file named by hand) |
| `pytest` | 208 pass, 2 skipped |

## Published

Uploaded on 22 December 2026 with the owner's approval, add-only, manifest last:

```sh
DRY_RUN=1 scripts/ww/publish_search.sh <pack> us-20261217-v1    # bucket 10.83 GB, this upload 2.06 GB, after 12.88 GB
scripts/ww/publish_search.sh <pack> us-20261217-v1
```

All three files were downloaded again through the public address and match by sha256. The app's search code then answered from that address with
an empty cache (Seattle user): "coffee in austin" and "1600 Pennsylvania Ave Washington DC" each fetched 8.4 MB.

The app was driven on an iPhone 17 simulator (iOS 27.2), freshly installed, no region data, location Seattle, reading the published set: "coffee in austin" listed five
Austin coffee places and Austin itself; the Gas chip listed Seattle gas stations by distance; "Search this area", with the map over Raleigh, changed the list to
gas stations in Cary and Raleigh (distances are then from the map's centre).

## Not done

- The 85% target: 83.7%, for want of addresses. The next version can add the lists marked "in" above.
- A message of its own when the search data is not published or not reachable: today it reads like a missing connection. It comes with the layer manifest (NAV-8).
- No measurement on an iPhone or over a cellular network, so the 1.5 s cold target of US-17 is not shown.
- "Open now" in the results (US-17): the data has no opening hours.
- A sight in another city typed without the city ("space needle" from Durham) is not found; "space needle seattle" is.
- Saved areas (NAV-5) do not include search yet. `ShardArchive.shards(minLat:...)` and `pin(_:)` are there for it; the saved-area screen has to call them.
- Stops along a route open at most 40 shards from where the driver is, which can be less than a long route.
- `refresh_us.py` (NAV-8) expects one file per shard in the bucket; it has to publish the packed file instead.
- #300 (one publish command for everything) is NAV-8's and stays open.
