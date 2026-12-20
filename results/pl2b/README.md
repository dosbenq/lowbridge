# PL-2b: snapper time limit, faster search and wider-corridor fallback

Code: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/SketchSnap.swift` (`Engine.snapSketch`), CLI flags in `lowbridge-route snap`,
tests `SketchSnapTests`. Table generator `scripts/pl2b/summarize.py`; raw metrics in `results/pl2b/*.metrics.json`.
The PL-3 scorer and its limits are untouched (mean <= 500 m, Hausdorff <= 1500 m, detour <= 1.5); no threshold was changed.

## What changed

1. **Time limit.** `SketchSnapParams.timeLimit_s` (default 60 s, whole snap) and `attemptLimit_s` (default 20 s, one attempt).
   The search and the corridor walk check the clock every 1024 steps. An attempt that runs out is abandoned and the next, wider
   corridor is tried; when the whole budget is spent the result has `timedOut = true`, no route, and `relaxLevel = -1`. `attemptMaxStates` caps the states
   per attempt without the clock (used by the tests). The index build is not part of the limit. CLI: `--time-limit`, `--attempt-limit`, `--max-states`.
2. **Faster search: A*.** The heuristic is the exact cost to finish in the same problem with the stage, turn-restriction, U-turn and lag rules dropped
   (a backward Dijkstra over the corridor roads from the end of the sketch). That problem is a relaxation, so the heuristic never
   overestimates (admissible) and it is exact distances in a graph (consistent). It is built only when the corridor reachable from the start has at most
   250k edges and within a third of the attempt's time; larger (the wide levels) fall back to plain Dijkstra. `--no-astar` / `astar = false` gives the PL-2 search.
   The heuristic also proves a pocket at once: if no corridor road path from the start reaches the end, the search expands 0 states.
   **Same routes:** of the 20 sketches that have a route in both runs, 19 have identical geometry before and after; h7 differs in 4 of 1069 points at a spur tip (an equal-length tie between two
   U-turn orders; same route length 118782 m, same scores). The unit test `testAStarFindsTheSameRouteAsDijkstra` asserts equal edges and length for A* and Dijkstra on both fixtures.
3. **Floor diagnostic.** Profiling showed the search was only 10 to 20 percent of the snap time at relax level 0 (for 01: 1.5 s total, 0.16 s in the level-0 search). The rest was the "floor"
   diagnostic (distance from the sketch to the nearest road, a 3 km query every 100 m). It now widens the radius in steps (250 m, 1 km, 3 km); the nearest road within a radius is
   the nearest overall, so the floor values are identical (checked on all 21 sketches) and it is several times faster. Most of the wall-time gain below is this, not A*; A* shows in the state counts.
   Edge sampling also stops at the first point beyond the corridor and searches fewer grid rings for narrow corridors (distances, and so results, are unchanged: the 4 km cap of PL-2 is kept).
4. **Wider-corridor fallback.** The relax ladder of PL-2 already retried with a wider corridor when a corridor had no route. What is new: a timeout (not only "no route") triggers the retry; the
   heuristic detects a pocket without searching; and the total budget bounds the ladder. Nothing was added to make 08, 09, 10 pass, because they pass already (below).

## Results

Machine: shared Mac, load varied during the runs (load average from 5 to 150), so wall times are noisy. Times below are the best of two runs per side, the "before"
binary built from origin/main (079cd3b) and the "after" from this branch, run alternately on the same graph (`data/m3/north-carolina.graph`). Snap time excludes load and the one-off snap index build (about 5 s).
States are deterministic. Both sides were run with the default limits of this branch for "after" (60 s / 20 s) and no limit for "before".


### The 10 PL-3 sketches (road-tracing set on main)

| sketch | before s | after s | speed-up | states before | states after | before | after |
|---|---|---|---|---|---|---|---|
| 01-raleigh-durham | 1.5 | 0.2 | 6.1x | 86,598 | 232 | PASS (mean 209, Haus 882, detour 1.00, relax 0) | PASS (mean 209, Haus 882, detour 1.00, relax 0) |
| 02-durham-chapel-hill-spur | 1.1 | 0.2 | 5.4x | 74,106 | 18,589 | PASS (mean 188, Haus 920, detour 0.88, relax 0) | PASS (mean 188, Haus 920, detour 0.88, relax 0) |
| 03-triangle-loop | 4.8 | 1.2 | 4.1x | 531,197 | 396,466 | PASS (mean 198, Haus 976, detour 0.94, relax 0) | PASS (mean 198, Haus 976, detour 0.94, relax 0) |
| 04-wilmington-beaches | 1.7 | 0.4 | 3.9x | 220,559 | 144,006 | PASS (mean 167, Haus 1001, detour 0.94, relax 0) | PASS (mean 167, Haus 1001, detour 0.94, relax 0) |
| 05-hwy12-outer-banks | 0.3 | 0.1 | 3.2x | 38,086 | 1,793 | PASS (mean 254, Haus 911, detour 0.99, relax 0) | PASS (mean 254, Haus 911, detour 0.99, relax 0) |
| 06-i40-wilmington-raleigh | 1.6 | 0.3 | 5.7x | 87,345 | 459 | PASS (mean 198, Haus 841, detour 1.02, relax 0) | PASS (mean 198, Haus 841, detour 1.02, relax 0) |
| 07-i85-charlotte-greensboro | 5.3 | 0.7 | 7.6x | 354,730 | 9,753 | PASS (mean 209, Haus 994, detour 1.02, relax 0) | PASS (mean 209, Haus 994, detour 1.02, relax 0) |
| 08-blue-ridge-asheville-loop | 6.2 | 1.1 | 5.5x | 321,051 | 212,966 | PASS (mean 185, Haus 992, detour 1.06, relax 0) | PASS (mean 185, Haus 992, detour 1.06, relax 0) |
| 09-greensboro-mount-airy-loop | 8.8 | 1.4 | 6.4x | 681,879 | 465,952 | PASS (mean 180, Haus 821, detour 0.99, relax 0) | PASS (mean 180, Haus 821, detour 0.99, relax 0) |
| 10-morehead-kinston-raleigh-durham | 7.5 | 0.8 | 9.0x | 457,798 | 1,255 | PASS (mean 192, Haus 885, detour 1.02, relax 0) | PASS (mean 192, Haus 885, detour 1.02, relax 0) |
| **total** | 38.9 | 6.5 | 6.0x | | | pass 10/10 | pass 10/10 |

### The 8 held-out sketches (`results/pl2/heldout`)

| sketch | before s | after s | speed-up | states before | states after | before | after |
|---|---|---|---|---|---|---|---|
| h1-fay-ral | 2.3 | 0.3 | 9.1x | 81,408 | 194 | PASS (mean 174, Haus 901, detour 1.00, relax 0) | PASS (mean 174, Haus 901, detour 1.00, relax 0) |
| h2-gvl-rmt-ral-spur | 3.8 | 0.5 | 8.2x | 180,160 | 32,453 | PASS (mean 218, Haus 1020, detour 1.01, relax 0) | PASS (mean 218, Haus 1020, detour 1.01, relax 0) |
| h3-hic-clt-sal-loop | 9.2 | 1.0 | 9.3x | 652,336 | 127,358 | PASS (mean 210, Haus 1053, detour 1.00, relax 0) | PASS (mean 210, Haus 1053, detour 1.00, relax 0) |
| h4-bur-gso-wsm | 4.5 | 0.5 | 9.8x | 289,313 | 470 | PASS (mean 160, Haus 892, detour 1.01, relax 0) | PASS (mean 160, Haus 892, detour 1.01, relax 0) |
| h5-lum-fay-gol | 2.4 | 0.3 | 7.7x | 163,814 | 645 | PASS (mean 175, Haus 887, detour 1.02, relax 0) | PASS (mean 175, Haus 887, detour 1.02, relax 0) |
| h6-avl-hic | 3.2 | 0.4 | 8.2x | 132,387 | 300 | PASS (mean 227, Haus 830, detour 1.03, relax 0) | PASS (mean 227, Haus 830, detour 1.03, relax 0) |
| h7-ilm-lum-spur | 1.3 | 0.2 | 6.6x | 62,751 | 19,669 | PASS (mean 279, Haus 1062, detour 0.98, relax 0) | PASS (mean 279, Haus 1062, detour 0.98, relax 0) |
| h8-dur-rmt-gvl | 5.7 | 0.7 | 8.0x | 299,110 | 71,484 | PASS (mean 197, Haus 867, detour 1.03, relax 0) | PASS (mean 197, Haus 867, detour 1.03, relax 0) |
| **total** | 32.3 | 3.8 | 8.6x | | | pass 8/8 | pass 8/8 |

### Old straight-line PL-3 sketches 08, 09, 10 (the river-pocket cases; commit d268ad3)

| sketch | before s | after s | speed-up | states before | states after | before | after |
|---|---|---|---|---|---|---|---|
| 08-blue-ridge-asheville-loop | 48.1 | 39.3 | 1.2x | 5,495,723 | 3,192,938 | FAIL (mean 1454, Haus 11495, detour 1.42, relax 8) | no route (timed out) |
| 09-greensboro-mount-airy-loop | 35.9 | 31.9 | 1.1x | 5,516,482 | 5,510,767 | FAIL (mean 538, Haus 3886, detour 1.16, relax 7) | FAIL (mean 538, Haus 3886, detour 1.16, relax 7) |
| 10-morehead-kinston-raleigh-durham | 24.6 | 27.7 | 0.9x | 2,802,494 | 2,788,715 | FAIL (mean 656, Haus 5776, detour 1.20, relax 8) | FAIL (mean 656, Haus 5776, detour 1.20, relax 8) |
| **total** | 108.7 | 98.9 | 1.1x | | | pass 0/3 | pass 0/3 |


### 08, 09 and 10: do they pass now?

- **In the PL-3 set on main (road-tracing sketches, #325): they passed before and pass now,** all at relax level 0 (mean 180 to 192 m, Hausdorff 821 to 992 m, detour 0.99 to 1.06). There was no
  river-pocket failure to fix in this set, so the fallback is not exercised by it. The 10/10 and 8/8 before and after are identical in every score.
- **The river-pocket failures belong to the older straight-line sketches** (commit d268ad3; get them with `git show d268ad3:results/pl3/sketches/<name>.json`). They still **cannot pass the scorer** and I did not loosen it:
  - old 08: the sketch is up to 2772 m from any road, over the 1500 m Hausdorff limit whatever the snapper does. Before: a route after 48 s at relax level 8 (mean 1454 m, Hausdorff 11.5 km: FAIL).
    After: the wide-lag attempt (level 8) hits the 20 s attempt limit, so the snap ends with no route and `timedOut`. The old route failed the scorer anyway; the app should tell the user the drawing leaves the roads (`floor_max_m`).
  - old 09: floor 785 m, so it could pass in principle, but the pockets force a detour: the route found at relax level 7 (the wider corridor) has mean 538 m and Hausdorff 3886 m, same as before. FAIL on mean and Hausdorff.
  - old 10: floor 1774 m, over the limit. Route found at level 8 as before (mean 656 m, Hausdorff 5776 m): FAIL.
  - Their wall time barely moved (28 to 39 s): the wide levels have corridors of millions of edges, above the A* size cap, so they run plain Dijkstra and the time is spent in the search. A faster wide search is still not done.

## Tests

`swift test` in `engine/swift/LowbridgeEngine`: 191 tests, 0 failures. New in `SketchSnapTests`: A* equals Dijkstra on both fixtures; the heuristic rejects the river pocket at level 0 with 0 expanded
states; a zero time limit stops with `timedOut`; an attempt that runs out of states falls back to the wider corridor (level 1 finds the route), with no budget every attempt times out, with room level 0 succeeds.
The existing river test (levels 1 to 5 skipped, route at level 6) is unchanged and passes. No new Swift package, so `.github/workflows/ci.yml` needs no change.

## Not verified

- Only North Carolina and road-tracing sketches; no hand drawing from the app (PL-1). The app does not call `snapSketch` yet, so the default limits are not wired to any UI.
- Timings are the best of two runs on a loaded machine. The speed-up of the road-tracing sets (6 to 9 times) is mostly the floor change; A* alone cut states by up to 370 times but loops (03, 08, 09, h-loops) only by about a third, because the relaxed heuristic does not know a loop has to be driven.
- The wide levels (corridors of millions of edges) are not faster; the 60 s total limit applies and old 08 now returns no route instead of a route that fails the scorer.
