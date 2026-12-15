# LB-079 follow-up: POI coverage, and Overture Maps Places as a second source (LB-084, #241)

**Short answer.** The zero-match bug (#230) was in the search code, and #240 fixes it: 116/116 test queries now pass on the
index already on the phone. Coverage is a separate problem, and it is real. OSM probably lacks about half or more of Durham's
eating places (an upper bound, see below). Overture Places would fill much of that gap. Its licence allows us to ship it, and a
Durham prototype shows the gain. It also brings duplicates, stale records and company-registry rows, so it needs filtering,
a dedupe step and a small app/format change before it ships.

All numbers come from `scripts/lb079/overture_coverage.py`, run on the shipped index (data/m8, search 1.2) and Overture release
**2026-11-18.0**. The data is kept under `data/lb079/` and is not committed.

## Licence and attribution (checked on docs.overturemaps.org and cdla.dev, 2026-12-15)

- The Places theme contains **no OpenStreetMap data**. Each record carries its source licence:
  - CDLA-Permissive-2.0: all 600,738 NC records (Meta, Microsoft, BrightQuery, Uberall, DAC, PinMeTo, Birdeye, OpenTravel, RenderSEO, and Overture's own conflation)
  - Apache-2.0: 29,726 records that also come from Foursquare
  - CC0-1.0: 7,871 records that also come from AllThePlaces
- **CDLA-Permissive-2.0.** Data may be shared "so long as the Data Recipient makes available the text of this agreement". It
  asks for no attribution line beyond that, and it places no restriction on Results (what is computed from the data).
- **Apache-2.0 (Foursquare).** Ship the licence and Foursquare's NOTICE file. Overture's attribution page gives the line
  "Copyright 2024 Foursquare Labs, Inc. All rights reserved." and notes the data was transformed to the Overture schema.
- **CC0 (AllThePlaces).** No conditions.
- **No other per-source restrictions** are listed for Places.
- **The merged index stays ODbL** (my reading; the owner should confirm). Our index is already a derivative of OSM under
  ODbL. Overture warns that joining its data with OSM can make the result an ODbL derivative database. Adding permissive data
  to it is allowed. We must ship the CDLA
  text and the Foursquare NOTICE with the app.
- **Attribution to add in the app (About and map credits):** "Places: Overture Maps Foundation (CDLA-Permissive-2.0;
  Foursquare data Apache-2.0)", next to the existing "© OpenStreetMap contributors".

## Size (North Carolina)

| | records | on disk |
|---|---|---|
| Overture places inside the NC boundary (Overture divisions polygon `US-NC`) | 600,738 | 47 MB parquet (the columns we use) |
| ... in a stop or food category, confidence >= 0.8, open, with at least one provider besides BrightQuery | 57,347 | |
| OSM POIs in the m8 index | 137,537 | 204 MB index (all kinds) |

About 62% of the Durham candidates had no OSM match. On that basis a statewide merge would add roughly **35,000 POIs**, about
+10 MB to the index. The Durham prototype added 609 rows for +0.16 MB.

Record quality:
- `operating_status`: 446,576 open, 141,830 unknown, 12,329 permanently closed.
- Confidence percentiles (p10 / p25 / p50 / p75 / p90): 0.47 / 0.74 / 0.92 / 0.92 / 0.99. Overture says scores are not
  calibrated across providers.
- The `categories` field was removed in the September 2026 release; use `taxonomy` and `basic_category`.

## Mapping to the stop categories

Overture categories are matched on `taxonomy.primary` or `basic_category`, as in `STOP` in the script. Counts are NC records
with confidence >= 0.8 that are not closed, next to the OSM index's own tags:

| category | Overture values | Overture NC | OSM index NC |
|---|---|---|---|
| fuel | gas_station | 5,129 | 3,515 |
| ev_charging | ev_charging_station | 263 | 405 |
| coffee | coffee_shop, cafe | 2,912 | 1,275 |
| pharmacy | pharmacy, drugstore, pharmacy_and_drug_store | 1,904 | 1,074 |
| restaurant | restaurant, casual_eatery, fast_food_restaurant, food_court | 29,742 | 12,984 |
| fast_food | fast_food_restaurant | 3,555 | 5,278 |
| pizza | pizza_restaurant | 2,934 | 1,257 |
| bakery | bakery, donut_shop | 1,431 | 315 |
| ice_cream | ice_cream_shop, frozen_yogurt_shop | 964 | 429 |
| grocery | grocery_store, supermarket | 2,573 | 1,686 |
| convenience | convenience_store | 3,712 | 2,521 |
| restroom | (none) | 0 | 1,696 |
| bank | bank, bank_or_credit_union | 3,636 | 1,633 |
| hospital | hospital | 1,092 | 173 |
| car_wash | car_wash | 861 | 424 |
| atm | atm | 5,099 | 559 |
| parking | parking, parking_lot | 265 | 41,650 |
| hotel | hotel, motel | 2,485 | 2,182 |

- The food categories added in #240 map directly from `taxonomy.primary`: `thai_restaurant`, `sushi_restaurant`,
  `burger_restaurant`, `barbecue_restaurant`, `breakfast_and_brunch_restaurant`, `hot_dog_restaurant` and so on.
- **Keep OSM for restrooms, parking and EV charging.** Overture has almost none.
- Overture "hospital" also covers clinics, which inflates that count.
- Overture's "fast_food_restaurant" is a narrower class than OSM's `amenity=fast_food`, which is why its count is lower.

## How complete is OSM? (Durham)

There is no full ground truth for "every restaurant in Durham", so three measures are used. A place counts as present in OSM
when an OSM POI lies within 150 m with the same `brand:wikidata` or a similar name (a normalised name or brand prefix, or
difflib ratio >= 0.75). The box is the city and its edges (35.90–36.08 N, 79.00–78.80 W).

| sample | present in OSM |
|---|---|
| Overture eating places in Durham, confidence >= 0.9, open, at least one provider besides Overture, matched against **all** OSM POIs | **412 / 1,063 (39%)** |
| same, matched against OSM food tags only | 394 / 1,063 (37%) |
| Overture food places, confidence >= 0.8, not closed (food tags only) | 405 / 1,148 (35%) |
| *the other way:* OSM food POIs that Overture also has | 418 / 494 (85%) |

**Is the 150 m matcher missing real pairs?** I hand-checked a random 30 of the unmatched likely-real places, looking for any OSM
POI with a similar name at any distance:
- **27 of 30** have no similarly named OSM POI within 2 km. Examples: Koumi Japanese Restaurant, The Blue Note Grill, Little
  Bull, Parker and Otis, Boricua Soul, a Pizza Hut.
- **3 of 30** have one 0.5–2 km away. Sho Nuff Seafood (2.1 km) and a Chick-fil-A (1.5 km) look like the same place with a
  different position in each source. The third is a false name hit ("Orient Garden" against "Wind Garden").
- So matcher false negatives are about 10%, and they are position disagreements rather than name misses.

**Chain branches from brand store locators.** AllThePlaces (CC0) records in the Triangle box (35.60–36.20 N, 79.20–78.45 W)
that have an OSM POI within 150 m, by category. Blink EV chargers (70 rows) and ATMs (bank-branded) are left out because they
would dominate the total.

| category | in OSM / in the store locators |
|---|---|
| fuel | 62 / 102 (61%) |
| grocery | 12 / 18 |
| bank | 6 / 15 |
| hotel | 4 / 12 |
| restaurant | 18 / 96 (19%) |
| fast_food | 6 / 58 (10%) |
| coffee, pharmacy, bakery, ice cream, convenience, pizza | 10 / 35 |

**The food rows here are unreliable.** Overture's 8 Triangle Chipotle records all come from AllThePlaces, and none is within
150 m of any of the 26 Chipotles OSM maps in the same box; the nearest are 2–5 km away. Either those AllThePlaces positions
are wrong, or they are a different subset of branches. I could not tell which without visiting. Use the fuel and grocery rows
as the cleaner signal.

What these numbers mean:
- **The places OSM has are mostly real and correctly placed.** 85% of OSM food POIs in Durham also appear in Overture.
- **OSM probably lacks about half or more of Durham's eating places.** About 61% of Overture's likely-real eating places have
  no OSM counterpart, and the hand check suggests only about 1 in 10 of those is a matching miss. This is an **upper bound** on
  OSM's gap, because Overture records are not verified to exist (next point).
- **Overture is not ground truth.** Its unmatched rows include:
  - company-registry rows from BrightQuery, such as "Snguyen Enterprise Inc" and "Mswg Chapel Hill, Llc"
  - food trucks and candy stores
  - possibly stale records. "Magnolia Grill" in Durham is marked open (confidence 0.92, from Foursquare). I believe it closed
    years ago but did not verify that.

Sample of high-confidence Overture places with no OSM match (from a random draw of 20). Most look like real restaurants:
Koumi Japanese Restaurant, China Star, Orient Garden, Jason's Deli, The Blue Note Grill, Trattoria Salve, Lucia Bar Italiano,
a Wendy's, Penn Station Subs, Pure Vegan Cafe, a Starbucks and Panaderia la abeja.

## Dedupe and merge plan

1. **Filter Overture.**
   - Keep stop and food categories only.
   - Keep `confidence >= 0.8` and `operating_status` open or unknown; drop permanently closed.
   - Require at least one provider besides `Overture`, `Overture-signals` and `BrightQuery`. A BrightQuery-only record is a
     business registration, not a storefront.
   - Drop names ending in Inc, LLC, Corp, Enterprises, Holdings or Ltd.
2. **Match to OSM.** A record matches when an OSM POI lies within 150 m and either:
   - has the same `brand:wikidata`, or
   - has a similar name to the Overture name or brand: same normalised name ignoring case, apostrophes, "&"/"and" and generic
     words, or one name a prefix of the other, or difflib ratio >= 0.75 on sorted words.

   Matched records are dropped: **OSM wins**, because its geometry, tags and ODbL lineage are what routing uses. Optionally,
   copy Overture's brand wikidata or cuisine onto the OSM row when OSM lacks it.
3. **Add the unmatched records** as POIs:
   - category → `poi_tag.amenity` / `shop` / `cuisine` via the table above
   - brand and `brand_wikidata` from Overture's brand
   - context from the Overture locality
   - deduplicate the Overture records against each other first, by the same rule (the prototype saw "Panaderia Pahuatlan" twice)
4. **Index format (search 1.3, additive).** Add a `source` column, or use `osm_type = 'o'` plus a side table holding the GERS
   id, so the app can attribute Overture rows and the ids stay stable. Old apps read the extra rows as ordinary POIs. Ranking
   could also favour OSM rows slightly when a name ties.
5. **App.** Add the attribution above, and ship the CDLA text and the Foursquare NOTICE in About.
6. **Refresh.** Overture releases monthly. Rebuild the merge with each OSM rebuild, from the same release, recorded in `meta`.

## Prototype: Durham merge

```
uv run --with duckdb python -I scripts/lb079/overture_coverage.py merge data/lb079/overture_places_nc.parquet \
    data/m8/north-carolina.search.sqlite data/lb079/durham-overture-proto.search.sqlite data/lb079/overture_only_queries.json
```

The prototype index is m8 plus Durham Overture food places that pass filter 1 and have no OSM match by rule 2:
- 986 Overture food places passed the filter, 377 matched OSM, and **609 were added**.
- Output: `data/lb079/durham-overture-proto.search.sqlite`, for local testing only and not for shipping. The code is #240's
  search code.

| query list | m8 (OSM only) | prototype (OSM + Overture, Durham) |
|---|---|---|
| 40 Overture-only Durham places by name, from downtown (pass: a top-5 result within 250 m of the place) | **1 / 40** | **37 / 40** |
| same, from 1 km away from the place | 1 / 40 | 40 / 40 |
| #240's 116-query list (expected ids are OSM ids) | 116 / 116 | 107 / 116 |

Why 9 of the 116 queries now "fail":
- **7: a nearer Overture record now ranks first,** so the OSM answer key no longer matches. Examples: a Starbucks 3.3 km away
  instead of 6.7 km; the nearest Chinese and seafood places, coffee 0.2 km away, and pho. For `jersey mikes`, nearer branches
  fill the top 5. Whether those Overture places exist was not checked.
- **2 are ranking regressions to fix before shipping.** In both, an Overture record named exactly like the query beats a nearer
  OSM branch with a longer name:
  - `tropical smoothie`: Overture "Tropical Smoothie" 10.6 km away beats OSM "Tropical Smoothie Cafe" 7.1 km away.
  - `chipotle mexican grill` from Raleigh: an Overture record 26.8 km away comes first.

  Copying Overture's brand onto the rows, so brand expansion applies, and deduping chains by `brand_wikidata` should fix both.

## Recommendation

**Do LB-084** with the plan above: the filter, OSM-wins dedupe, the search 1.3 `source` column, attribution, and a statewide
rebuild into a new data dir. Then score the merge against a store-locator answer key (AllThePlaces) rather than OSM ids.

Before shipping, check by hand:
- a random 50 of the added Durham places, against street-level imagery or a visit, for existence and position
- the stale-record rate, using places known to have closed

## Reproduce

1. Download Overture places for the NC bounding box. This is DuckDB against the public bucket; only the columns used are kept.

   ```sql
   INSTALL httpfs; LOAD httpfs; INSTALL spatial; LOAD spatial; SET s3_region='us-west-2';
   COPY (SELECT id, names.primary AS name, taxonomy.primary AS cat, taxonomy.hierarchy AS hier, taxonomy.alternates AS cat_alt,
                basic_category, brand.names.primary AS brand, brand.wikidata AS brand_wikidata, confidence, operating_status,
                list_transform(sources, lambda s: s.dataset) AS datasets, list_transform(sources, lambda s: s.license) AS licenses,
                addresses[1].region AS region, addresses[1].locality AS locality, ST_X(geometry) AS lon, ST_Y(geometry) AS lat
         FROM read_parquet('s3://overturemaps-us-west-2/release/2026-11-18.0/theme=places/type=place/*', hive_partitioning=1)
         WHERE bbox.xmin BETWEEN -84.33 AND -75.46 AND bbox.ymin BETWEEN 33.84 AND 36.59)
     TO 'data/lb079/overture_places_nc_box.parquet' (FORMAT parquet);
   ```

2. Clip to the NC polygon (`theme=divisions/type=division_area`, `region='US-NC'`, `subtype='region'`) with `ST_Contains`, and
   write `data/lb079/overture_places_nc.parquet`.
3. Run `uv run --with duckdb python -I scripts/lb079/overture_coverage.py stats data/lb079/overture_places_nc.parquet data/m8/north-carolina.search.sqlite`.
