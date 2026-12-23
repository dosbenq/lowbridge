# NAV-1c: long trips read twice the roads since the new arrival times (#365)

**New York to Los Angeles reads 173 MB of roads again instead of 349 (157 before #350), and the whole app peaks at 413 MB while planning and starting it.** The cause was #350, as suspected: the planner took towns for open country wherever only the highways were loaded. A small table of the towns, shipped with
the app, fixes it. 104 of 105 trips have the same route as with `main`'s planner; the other one takes 12 s longer in 18.8 h. "Roads are on your phone" is now true when it is said. Simulator and Mac; no iPhone.

## The cause

Since #350 a road in a town is slower than the same road in the country. The engine tells a town by the junctions around the road. A long trip's bound works on highways whose side streets are not loaded, so there every town looked like open country, and a way round
looked faster than it is. For New York to Los Angeles:

| | Before #350 | `main` | This branch |
|---|---|---|---|
| First route found | 143,080 s | 139,461 s, too fast by 39 min | 141,800 s |
| Best route | 143,084 s | 141,804 s | 141,804 s |
| Roads possible at first / with their cells read | 1.05 / 1.05 million | 2.89 / 1.20 million | 1.18 / 1.19 million |
| Local cells read | 197 | 622 | 222 |
| Rounds | 2 | 3 | 2 |

`main` read 422 more cells to find that the ways through them were slower after all.

## What changed

- **Town squares.** The highway skeleton in the app now has a table of the 0.01 degree squares that are towns: 317,187 of them, made from every road of the published cells by the engine's own rule. The bound and the search use it where side streets are missing. The file grows by 0.3 MB to 3.0 MB.
- **A looser first route no longer leaves roads out.** A bound that is a little over the 3.5 million roads is tried once with less time to spare. Marfa to Hazard needed this: its route is proven without a warning.
- **Far over the budget, no more cells are read** to complete a bound that is cut anyway.
- **The budget follows the phone's memory** (`os_proc_available_memory`): 150 bytes a road, with 150 MB kept for the rest of the app. Before, the caps were the same on every phone.
- **The roads of the trip being driven are not dropped from the cache**, whatever its limit. They were fetched nearest first and dropped oldest first, so the ones needed soonest went first.
- **"Roads for the rest of this trip are on your phone" is only said when all of them are.** Else it says how far they reach.

## The table never calls country a town

That would make the bound charge a road too much and could lose the best route. `lowbridge-cells towns` compares the shipped table with the engine's answer on whole graphs made from the same cells (`whole_from_cells.py`), for every road:

| Area | Roads | Town only in the table | Town only in the engine (harmless) |
|---|---|---|---|
| Colorado | 1.63 million | **0** | 0 |
| Utah and Nevada | 1.85 million | **0** | 0 |
| Washington and Oregon | 3.09 million | **0** | 0 |
| Arizona and New Mexico | 2.66 million | **0** | 0 |
| North Carolina and around | 5.54 million | **0** | 122 |

Against our older North Carolina graph, made from another OSM extract, 967 of 3.19 million roads differ. So the table belongs to one set of cells, like the skeleton it is in: the app only uses it with that set, and the monthly refresh makes both.
**Source and licence:** computed from the published cells alone, which are OpenStreetMap data of 2026-12-15 (ODbL). No other source.

## Against `main`'s planner

On the final merged code (b6403e0). `main`'s engine as of f51f47c, the last one before the early start (#369), which plans the same whole routes. Engine on the Mac, iOS malloc setting, one process a trip.

**49 national trips of `us_sanity.py` and their 7 reversals: all 56 the same.** The 24 long trips and the 25 with stops or avoided roads:

| | `main` | This branch |
|---|---|---|
| New York to Los Angeles, read and peak | 349 MB, 618 MB | **173 MB, 338 MB** |
| Los Angeles to New York | 349 MB, 620 MB | **172 MB, 337 MB** |
| New York to Los Angeles avoiding tolls | 363 MB, 658 MB | **213 MB, 405 MB** |
| 24 long trips, read together / largest peak | 2,810 MB / 620 MB | **2,402 MB / 441 MB** |
| 25 with stops or avoided roads | 2,219 MB / 658 MB | **2,007 MB / 496 MB** |

- **48 of 49 routes are the same in every field.** Durham to Boston avoiding highways takes 12 s longer in 18.8 h. It is over the road budget in both versions (over 10 million roads are possible), so neither shows the best route for certain; both say so.
- That trip peaks at 496 MB, `main` at 520. `main` started from a time 53 min too low and needed 12 rounds to come up to the real one; this branch needs 4. Its peak is in joining the roads that are left, over 3 million. A first version of this branch read 493 cells to complete a bound of 11.8 million roads that is then cut, and peaked at 678 MB; it now stops reading once the count is over twice the budget.
- The 24 long trips read 2,227 MB before #350. What is left over that is the wider spread of ways that are nearly as fast at the new speeds.
- **North Carolina:** 148 of 148 trips the same as on the whole graph, with a skeleton made from the same cells.

## In the app

Release build of b6403e0, iPhone 17 Pro simulator, iOS 27.2, a new install for each run, the published cells over the Mac's own connection. Guidance is started when the trip is planned. The peak is the whole app's, map included.

| Trip | Peak memory | Roads read | Roads of the way stored |
|---|---|---|---|
| New York to Los Angeles | **413 MB** | 165 MB | all 4,490 km; 91 MB |
| The same with the cache limit at 60 MB | 409 MB | 165 MB, then 81 MB again | all 4,490 km; the cache holds 91 MB |
| New York to Los Angeles avoiding tolls | 545 MB | 201 MB | all 4,535 km |
| Durham to Boston avoiding highways | 492 MB | 231 MB | all 1,270 km |

Before, the app with `main`'s planner peaked at 759 MB on New York to Los Angeles (in NAV-1b's slow-network run, where the trip was planned but not started), and a drive showed "ready" with 86 km stored without a gap.

## Is the memory safe on a phone?

- **iPhone 15 Pro: yes, by a wide margin.** In WW-7 this app finished trips there with peaks up to 1,216 MB, and iOS reported 3,020 MB still to give (LB-074's bench).
- **Phones with less memory were never measured.** There the budget now shrinks with what iOS reports: with 450 MB to give, 2 million roads. With fewer roads the route carries the warning; when not even the primary roads fit, the trip is refused with a message. This was tested with made-up numbers in a unit test, not on such a phone.

## The cache

Saved trips and areas do not count against the 300 MB and are not dropped by it: they are in a folder of their own. A unit test checks that, and that a trip of twice the limit stays whole while it is driven and makes room afterwards.
**The limit was not changed.** The roads along the way (what is kept while driving) are 91 MB for New York to Los Angeles; planning it reads 173 MB. Both fit in 300 MB.

## Not checked

- An iPhone. A refresh with a new set of cells: the script is the same, and the next monthly run makes the table.
