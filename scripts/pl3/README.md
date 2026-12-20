# PL-3: sketch-to-road snapping metric

Test sketches and a scorer for how well a snapped route follows a rough hand-drawn line.

- `results/pl3/sketches/*.json`: 10 test sketches (North Carolina).
- `scripts/pl3/make_sketches.py`: regenerates the sketches (deterministic; traces real roads with the engine, see "Sketch set").
- `scripts/pl3/score_sketch.py`: scores one route against one sketch, and runs a self-test.

## Formats

**Sketch** (agreed with PL-1 and PL-2, do not change):

```json
{"schema": "lowbridge.sketch.v1", "name": "01-raleigh-durham", "points": [[35.78, -78.64], [35.79, -78.63]]}
```

WGS84 `[lat, lon]` pairs in drawing order, at least 2 points.

**Route** (input to the scorer): a snapped polyline in the same `[lat, lon]` form, either
`{"points": [[lat, lon], ...]}` or a bare list `[[lat, lon], ...]`.

## Metric

Distances are in metres, measured in a local equirectangular plane. Both polylines are resampled every 25 m first.

- **Mean (symmetric):** average of (mean distance sketch to route) and (mean distance route to sketch).
- **Hausdorff max:** the larger of the two directed maxima, so a route that stops short or wanders off is caught.
- **Detour ratio:** route length / sketch length (haversine over the vertices).

### Thresholds

| Measure | Pass when | Why |
|---|---|---|
| mean (symmetric) | <= 500 m | Sketch jitter is 100 to 500 m (mean about 300 m). A route that follows the true road lies about that far from the drawn line even when snapping is perfect, so the limit sits at the top of the jitter range. A 300 m limit would fail correct routes. |
| Hausdorff max | <= 1500 m | About 3x the largest jitter. Allows a corner cut or a missed block, and fails a wrong road or a route that stops short. |
| detour ratio | <= 1.5 | Catches a route that takes a long way round (a river crossing, a wrong interchange). Sketch loops and hairpins are drawn in, so their ratio should stay near 1. |

A route passes only if all three hold. These are proposed defaults. Change `THRESHOLDS` in `score_sketch.py` after the first real routes are scored.

## Usage

Run from the repo root (`uv` syncs the project environment on first use):

```sh
uv run scripts/pl3/score_sketch.py --sketch results/pl3/sketches/01-raleigh-durham.json --route ROUTE.json
uv run scripts/pl3/score_sketch.py --sketch results/pl3/sketches/01-raleigh-durham.json --route ROUTE.json --json
uv run scripts/pl3/score_sketch.py --self-test
```

Exit codes: `0` pass, `1` fail, `2` bad input or self-test failure.

The self-test uses a synthetic 20 km sketch and checks four cases: identical route (passes), route 200 m off (passes, mean about 200 m), a 6 km spur into a wrong road (fails on Hausdorff and ratio), and a route covering only half the sketch (fails).

## Sketch set

**The sketches follow roads by construction.** An earlier version drew straight lines between city centres; several had points
more than 1.5 km from any road, so no snapper could pass them (PL-2 passed 3 of 10 and 0 of 8 on a second set, mostly for that reason).
Now `scripts/pl3/make_sketches.py` does this for each sketch:

1. Take NC waypoints (plus loops: a ring of 8 waypoints around a place; and hairpin spurs: out along a bearing and back).
2. Route each consecutive pair on the NC graph with the Lowbridge engine itself (`lowbridge-route batch`, fixed departure time). The joined geometry is a real driven road route.
3. Thin it like a hand drawing: keep every waypoint (so loops and spur tips survive), otherwise a vertex every 2 to 5 km, plus a vertex wherever the road would sit more than 600 m from the straight chord.
4. Jitter every kept vertex 100 to 500 m (direction drifts as a random walk). A sketch point is therefore on a road before jitter and within 500 m of the road trace after it; the generator checks this and stops otherwise.

Because the road route is the source, a correct snapper can come close. The remaining difficulty is the one a user meets: thin points, jitter, bends cut by straight chords, parallel roads, loops and spurs.
The sketches follow the engine's own router, so they favour roads the engine likes (an interstate between far cities); they do not test a drawing that deliberately takes a road the router would not.

Regenerate (needs `data/m3/north-carolina.graph`, not in git, and a release build of the router):

```sh
(cd engine/swift/LowbridgeEngine && swift build -c release)
uv run scripts/pl3/make_sketches.py --table        # --graph, --bin, --out override the defaults
```

**Oracle.** The generator also scores the untouched road trace against each sketch with `score_sketch.py`. That route is as good as a snapper can do, so it shows the set is passable (all ten pass with room) and how much of each limit the jitter alone uses.

| Sketch | Length (km) | Points | Oracle mean (m) | Oracle Hausdorff (m) | Oracle detour | Notes |
|---|---|---|---|---|---|---|
| 01-raleigh-durham | 37.2 | 13 | 222 | 774 | 1.04 | short, urban |
| 02-durham-chapel-hill-spur | 23.8 | 11 | 195 | 652 | 1.10 | hairpin spur |
| 03-triangle-loop | 108.9 | 46 | 205 | 882 | 1.07 | loop at Durham |
| 04-wilmington-beaches | 64.6 | 25 | 162 | 566 | 1.05 | coastal |
| 05-hwy12-outer-banks | 45.9 | 16 | 256 | 984 | 1.07 | coastal, barrier islands; ends at Duck RD2 (no routable edge within 500 m of the Corolla or Duck centre points) |
| 06-i40-wilmington-raleigh | 198.6 | 67 | 203 | 742 | 1.03 | long, flat |
| 07-i85-charlotte-greensboro | 148.7 | 47 | 219 | 714 | 1.03 | interstate |
| 08-blue-ridge-asheville-loop | 309.3 | 117 | 206 | 853 | 1.08 | mountains, spur |
| 09-greensboro-mount-airy-loop | 213.9 | 71 | 188 | 821 | 1.04 | loop near Mount Airy |
| 10-morehead-kinston-raleigh-durham | 280.7 | 93 | 209 | 736 | 1.03 | coast to piedmont |

The oracle Hausdorff (566 to 984 m) is already over half the 1500 m limit, so a snapper has about 500 to 900 m of slack for its own mistakes. The mean limit (500 m) leaves more than 240 m of slack.
All points lie inside the bounding box of the NC graph nodes in `data/m3/north-carolina.graph`.
