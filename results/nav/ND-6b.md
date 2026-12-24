# ND-6b: easier roads for Beginner on long trips

The calm search was limited to trips of 2 hours because one 671 km trip took about twice the memory with it
([ND-6.md](ND-6.md)). That was measured with `lowbridge-cells batch`, which has no long-trip thinning and keeps decoded
cells on the heap. The app plans long trips on thinned roads mapped from files. The limit is now **72 hours** (`max_fastest_s`), longer than any drive in the contiguous US.

## How the long search runs

The first version of this change ran the calm search inside every planning round of a long trip. The rounds then loaded more
cells around the calm route, and some peaks rose a lot (Bangor to Jacksonville 402 to 581 MB, one process routing all 74
trips). In the iOS simulator the whole app peaked at 670 MB planning New York to Los Angeles with that version; the normal
route was not measured on the same build (an earlier build peaked at 413 MB, [NAV-1c.md](NAV-1c.md)). So the rounds now plan the normal route only, and the easier
one is searched **once, on the roads the last round loaded**. It loads no cell and no road that the normal request does not.
On a phone with less free memory than 200 MB plus 100 bytes a road, it is left out and the route says `low_memory`.

## Memory, one process a trip

`lowbridge-cells trips --config auto,end4,pop30,long100 --lowmem` (the app's low-memory setting), release build on Linux,
peak RssAnon, published cells `us-20261215-v1`. These are the trips that rose most in the first version, and the longest.

| Trip | Hours | Normal MB | Beginner MB | Change |
|---|---|---|---|---|
| Miami to Seattle | 46 | 510 | 529 | +19 |
| Seattle to Atlanta | 37 | 312 | 321 | +9 |
| Seattle to Miami | 47 | 502 | 510 | +7 |
| Durham to Boston | 12 | 308 | 315 | +7 |
| San Francisco to Chicago | 29 | 231 | 236 | +5 |
| Boston to Durham | 12 | 310 | 314 | +3 |
| Key West to Neah Bay | 53 | 647 | 650 | +3 |
| Marfa to Hazard | 21 | 392 | 394 | +2 |
| Miami to Denver | 30 | 517 | 518 | +1 |
| cross-state-090 | 8 | 102 | 103 | +1 |
| New York to New Orleans | 19 | 284 | 284 | 0 |
| Los Angeles to New York | 39 | 403 | 403 | 0 |
| New York to Los Angeles | 39 | 405 | 404 | -1 |
| Dallas to Minneapolis | 14 | 261 | 260 | -1 |
| Rapid City to Memphis | 16 | 158 | 157 | -1 |
| metro-to-metro-016 | 12 | 292 | 288 | -3 |
| Bangor to Jacksonville | 21 | 351 | 348 | -4 |

All 17 got a calm route, the fastest route and the cells loaded were the same as for the normal request, and the search added
0 to 3 seconds of CPU.

## Route check

74 trips: every 28th of `scripts/nav/us_trips.json` (49), the 24 of `tests/nav/long-trips.json` and Key West to Neah Bay.
Plain and `--calm`, all trips in one process each way.

| Check | Result |
|---|---|
| Fastest route of a Beginner request against the normal request | **73 of 73 the same line and time** (the 74th has no route either way) |
| Calm routes | 40 calm, 27 no calmer route, 1 no hard turn, 5 trucks (ordinary route). Over 2 hours, 27 of 37 got a calm route |
| Cap of `min(20%, 8 minutes)` | never exceeded |
| Largest peak of any trip | normal 690 MB, Beginner 685 MB |
| Largest rise on one trip | 47 MB (66 to 113 MB, a short trip) |
| CPU time, all 74 | 619 s normal, 630 s Beginner (+2%) |

Trips under 100 km in a straight line use the short-trip planner, which this change does not touch: calm already ran
there in every round, and on four of them it loads one or two cells more than the normal request.

## Not checked

**Not measured on a phone.** On New York to Los Angeles the iPhone 15 Pro peaks at 0.91 GB for the normal route, about twice
what Linux shows, and Linux did not show the rise the simulator showed for the first version. `-cellBench YES ... -cellCalm YES`
measures the Beginner request the same way as the normal one, for that comparison. The version above has not been run in the
simulator either.
