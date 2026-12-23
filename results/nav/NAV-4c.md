# NAV-4, third part: fewer bytes for a first search (WORK IN PROGRESS, paused 22 December 2026, 23:35)

**Not ready to merge: it halves the bytes but loses about two points of top-5 score.** No pull request yet. Nothing was repacked or uploaded.

## What the branch does (`story/NAV-4-bytes`, on top of the address layers, #356)

- `PlaceFinder.search` reads shards nearest first, a few at a time (`steps`), and stops when what was asked for is closer than the nearest unread shard.
- Two rules stop early without an exact find, after 8 km (`nearlyFound`): the right street without the house number, and a name that starts with the typed first word.
- Address layers are read only for queries with a house number.
- The manifests of the published versions are in the app with every shard's byte offset (`scripts/ww/bundle_manifests.py`).
- `search-bench` with `COLD=1` empties the cache before every query and counts the bytes read.

## Measured, empty cache for every query, local copy of the published files

| | Before (#356) | Now |
|---|--:|--:|
| Every fifth query of the 7-city set (558): MB read, mean | 15.92 | 8.45 |
| p50 / p95 | 14.89 / 28.24 | 7.08 / 18.94 |
| Top 5, percent | **86.2** | **84.2** |

Lost, by class: names 95.7 to 90.0, addresses with city and state 82.8 to 76.6, names in another state 89.1 to 87.0, addresses with a city 81.4 to 80.0, typing errors 90.3 to 89.5.

Single queries (Seattle user), with the branch before the two `nearlyFound` rules: Space Needle 2.38 MB (7.9 before, measured by NAV-19), 1600 Pennsylvania Ave Washington DC 2.37 (8.4), coffee in austin
1.27 (8.4), 801 Broadway Seattle 1.30 (23.4). The Mac was loaded throughout, so there are no valid times.

## Next steps

1. Compare the failures of `data/nav4/eval/fifth-coldO.json` (before) and `fifth-coldN.json` (now), and find which rule loses each. First suspects: `nearlyFound` for addresses (the number
   exists on a street of that name farther out; use the door's town, or go on to 25 km) and for names (one shared first word is too weak).
2. Tighten until the score is 86.2 again on the same 558 queries, then run all 2,787 and North Carolina.
3. Run the package tests: 41 passed before the `nearlyFound` rules, none since. Build the app (only the shared derived-data folder).
4. Time the four queries over the public address on a quiet Mac, cold and warm.
5. If the average is still too high: plan, with sizes, to pack addresses apart from places and cut the address layers smaller (Minnesota is one 3.49 MB shard). No upload without asking.
6. Re-run `testDurhamQueriesOnRealIndex` (50 ms) on a quiet Mac on current code; the last quiet run was on the code of #347 (35 ms).
