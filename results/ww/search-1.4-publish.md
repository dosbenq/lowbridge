# Search 1.4: published North Carolina index, latency on an iPhone

## The file

In the `lowbridge` R2 bucket, under a new immutable prefix (nothing else in the bucket was changed):

`https://pub-beb60f9e073c4c5d991bb0788acb0a90.r2.dev/regions/north-carolina/search/1.4-20261216-c2414623/`

| Object | Bytes | sha256 |
|---|--:|---|
| `north-carolina.search.sqlite` | 317,509,632 | `c241462397307e144756c030efb2a1907c81a7bb26f0a8d080c609351535baa6` |
| `north-carolina.search.sqlite.xz` (preset 6) | 83,167,152 | `baf1ac664ac291f61ec0554033ed62ac3375f6a8051d851bb86306befe66e087` |
| `search-file.json` | 404 | the `search` entry for a region manifest ([regions.md](../../docs/interfaces/regions.md)) |

Both files were downloaded back through the public address and match; the `.xz` decodes to the raw sha256.

## How a phone gets it

No build has a default region manifest URL and the bucket has no region manifest, so **publishing the file changes nothing on any
phone by itself.** Today the file is copied into the app's data by hand:

```sh
xcrun devicectl device copy to --device <id> --domain-type appDataContainer --domain-identifier app.lowbridge.Lowbridge \
    --source north-carolina.search.sqlite --destination Documents/regions/north-carolina/north-carolina.search.sqlite
```

(This command has not been run as written here. Keep a copy of the old file first, and relaunch the app.) To offer it through About > Regions, a manifest has to list the **complete**
region (tiles, graph, search, terrain): reading `RegionPaths.install`, an install replaces the whole region folder, so an entry with only
`search` would remove the graph and the map. That was not tried.

## Older app

Checked with the code from before #308 (`f4f6f25`) on this file:

- Its `search-bench` gives the same pass counts as on the 1.3 index on all four suites: Durham 10/10, stops 18/18, restaurants 115/116, Overture 60/60.
- Its app build, on a simulator with this file installed, opens it and searches it (a 1.4-only place and `starbucks`).

## Latency on the iPhone

iPhone 15 Pro, iOS 26.6.2, Release build of main at `1615087` plus the `-searchBench` mode in `SearchBar.swift`, Low Power Mode off,
thermal state nominal throughout. 600 queries drawn (seeded) from the held-out split of the search quality set, each through
`SearchIndex.search` with the app's limit of 6 and the query's location. The three index files were run in turn, in one launch, three times
over. Wall time per query; the 150 ms typing debounce and drawing the list are not included.

| Index | p50 | p95 | p99 | Under 50 ms | p95 by pass | No results |
|---|--:|--:|--:|--:|---|--:|
| 1.2 (the file installed on the phone; version from the local file of the same size, 204 MB) | 10.4 ms | 46.0 ms | 81 ms | 95.8% | 46.8 / 46.9 / 44.3 | 231 of 600 |
| 1.3 (212 MB) | 9.9 ms | 41.4 ms | 80 ms | 96.3% | 44.0 / 41.2 / 39.8 | 191 of 600 |
| **1.4 (318 MB)** | **5.1 ms** | **32.0 ms** | 58 ms | 98.2% | 32.3 / 31.8 / 32.0 | 26 of 600 |

All three meet the 50 ms target at p95 with main's ranker, and 1.4 is the fastest. This is not like for like: the older files return nothing
for about a third of the queries. That 1.4 then spends less time in the typo and fallback readings is a likely reason, not something profiled.
The ranker from before #308 was not timed on the phone. These are warm-process numbers: the first pass is not cold from
flash, since the side files had just been copied to the phone.

To run it again: put `cases.jsonl` (lines of `{"q": ..., "focus": [lat, lon]}`) and any extra `*.sqlite` indexes in the app's
`Documents/searchbench/`, launch with `-searchBench YES -searchBenchPasses 3`, keep the app in front and read
`Documents/bench/search-latency.json`. `-searchBenchCleanup YES` removes `Documents/searchbench`.

## The search bar, on a simulator

Release build of main at `1615087`, fresh iPhone 17e simulator (iOS 27.2), this index, location set to downtown Durham.

| Typed | Result |
|---|---|
| `1911 Guess Rd, Durham, NC 27705` | 1911 Guess Road, Durham 27705; picking it drew a 6 min route |
| `3900 Barrett Dr Ste 300` | 3900 Barrett Drive, Raleigh |
| `coffee in raleigh` | six places in Raleigh 27601; one is `Teen Science Café Raleigh`, which is not a coffee shop |
| `1911 Geuss Rd` | 1911 Guess Road, Durham 27705 |
| `1911 gu` | 1911 Guess Road; the second line is only `27705`, without the town |
| `poplar place apa` | Poplar Place Apartments, Carrboro 27510, with the Overture credit |
| `99999 Guess Rd Durham` | three `Guess Road` rows (27701, 27704, 27705); nothing says the house number was not found |
