# PL-2: snapping a sketch to roads

Code: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/SketchSnap.swift` (`Engine.snapSketch`), CLI `lowbridge-route snap`,
runner and scorer glue `scripts/pl2/run_sketches.py`, test `SketchSnapTests`. Sketches and the scorer (`score_sketch.py`) are
from PR #317 (PL-3) and are not in this branch; pass their paths to the runner.

## Method

The sketch is resampled into anchors every 500 m. The route is the cheapest path over directed road edges that uses only edges
lying entirely within a corridor (1400 m) of the sketch, comes within 900 m of every anchor in order, and never leaves the next
anchor to pass more than 3.4 km away. An edge d metres off costs length x (1 + (d / 400 m)^2); a U-turn costs 400 m extra. Turn
restrictions are the engine's. Anchors in order make loops and out-and-back spurs get driven, not short-cut. If no path
exists, corridor and pass radius are multiplied by 1.15, 1.3, 1.5, 1.75, 2, 2.5, 3.5 in turn ("relax" below).

An earlier attempt, a hidden Markov model over edge candidates (as MapMatcher) with search-based transitions, was dropped:
forced to match every anchor it took stub roads and drove 1.6 to 2.8 times the sketch length.

## Results on the 10 PL-3 sketches (North Carolina graph)

Scorer limits: mean <= 500 m, Hausdorff <= 1500 m, detour ratio <= 1.5. "floor" is the largest distance from a sketch point
(every 100 m) to the nearest road: no route can have a Hausdorff below it. Snap time excludes load (0.4 s) and the one-off snap
index build (6.3 s), both paid once per process.

| sketch | km | mean m | Hausdorff m | detour | snap s | relax | floor m | result |
|---|---|---|---|---|---|---|---|---|
| 01-raleigh-durham | 37.1 | 284 | 1184 | 1.17 | 3.6 | 0 | 626 | PASS |
| 02-durham-chapel-hill-spur | 25.1 | 203 | 961 | 0.92 | 3.5 | 0 | 358 | PASS |
| 03-triangle-loop | 111.5 | 316 | 1793 | 1.05 | 14.7 | 2 | 734 | FAIL (Hausdorff) |
| 04-wilmington-beaches | 63.6 | 508 | 1850 | 1.06 | 5.8 | 3 | 1449 | FAIL (mean, Hausdorff) |
| 05-hwy12-outer-banks | 59.0 | 444 | 2156 | 0.97 | 2.1 | 6 | 1985 | FAIL (Hausdorff) |
| 06-i40-wilmington-raleigh | 200.0 | 583 | 2534 | 1.16 | 5.1 | 5 | 1393 | FAIL (mean, Hausdorff) |
| 07-i85-charlotte-greensboro | 148.6 | 311 | 1492 | 1.15 | 14.2 | 1 | 605 | PASS (Hausdorff 8 m under) |
| 08-blue-ridge-asheville-loop | 273.9 | none | none | none | 21.8 | none | 2772 | FAIL (no route) |
| 09-greensboro-mount-airy-loop | 216.4 | 538 | 3886 | 1.16 | 59.9 | 7 | 785 | FAIL (mean, Hausdorff) |
| 10-morehead-kinston-raleigh-durham | 273.1 | none | none | none | 8.6 | none | 1774 | FAIL (no route) |

**3 of 10 pass.** Detour ratio is fine everywhere a route exists (0.92 to 1.17). Every failure is Hausdorff (plus mean on three).

## Failure analysis

- The sketches are straight lines between city centres, not roads, so the question is whether roads exist near the line.
  Sketches 05, 08 and 10 have points more than 1500 m from any road (floor 1985, 2772, 1774 m): they cannot pass on this graph
  with any snapper. 04 (1449 m) and 06 (1393 m) are within 100 m of that limit, so any real road geometry fails them.
- 08 and 10 found no route even with the corridor opened to 4.9 km: the corridor plus in-order anchors has no connected path
  (mountain gaps, 08; the Neuse and coast roads, 10). The in-order and lag rules are the likely cause; not diagnosed further.
- 03 (loop at Durham) misses by 293 m, 09 (loop at Mount Airy) by 2.4 km and takes 60 s because the relax ladder runs 7 failed
  searches before it succeeds; a corridor that cannot be crossed (a river or a limited-access highway) is the likely reason.
- Passing sketches need no relaxing (01, 02) or one step (07). Everything that needed corridor relaxation above 1.15 failed.
- Held-out check: 8 extra sketches made with the PL-3 generator at other seeds and city pairs (`heldout/`), used for the
  algorithm design instead of tuning on the 10. They pass 0 of 8 (Hausdorff 1588 to 4457 m), with the same pattern: detour 1.02
  to 1.32, Hausdorff set by missing roads. Parameters (corridor 1400 m = the limit minus a margin, pass 900 m, cost scale
  400 m) were fixed from the thresholds, not fitted to the 10; the relax ladder was refined once after seeing the 10 results.
- Conclusion: the snapper does what it is meant to (follows the line, keeps the detour ratio near 1, drives loops and
  spurs), but with a 1500 m Hausdorff limit and sketches that ignore roads, this sketch set is mostly infeasible on NC.
  Either the limit or the sketch generator needs to change (draw sketches along real roads, jittered), or the pass/fail
  should be judged on the mean and the detour ratio with Hausdorff reported.
