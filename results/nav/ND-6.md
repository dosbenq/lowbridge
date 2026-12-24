# ND-5, ND-6: hard turns marked, and the calm route for Beginner

What was built: [docs/interfaces/calm.md](../../docs/interfaces/calm.md). Values are a **first guess to tune**, as the issues say.

## What was checked

| Check | Result |
|---|---|
| Engine tests | 273 of 273 pass, 13 of them new (`CalmRouteTests`): what is marked and what is not (left out of a one-way road, left-hand traffic, roundabout, ramp merge, exit ramp, big-road turn), the calm route inside the cap with ordinary reported times, the fastest kept when the calm one is over the cap, trips over 5 hours, ignored for waypoints, trucks and no turn costs, ordinary routes unchanged |
| App | builds for the iOS Simulator (Release not run). Not run on a simulator or phone: the change is the request the Beginner level sends |
| 107 North Carolina trips (30 a stratum from the 500-trip set, whole graph, midday) | 0 errors. **40 got a calmer route**, 67 kept the fastest (63 had no calmer route, 4 had no hard turn), none over the cap |
| 49 national trips (`scripts/nav/us_sanity.py` selection, graph cells, `lowbridge-cells batch --calm`) | 48 routed, 1 correctly "no connection" (Alaska to Hawaii), 0 other errors. **23 got a calmer route**, 24 of the 48 routed kept the fastest (23 no calmer route, 1 no hard turn), none over the cap |

## What the calm route cost and saved

| Set | Trips with a calm route | Extra time, median / largest | Hard turns saved, median / largest |
|---|---|---|---|
| NC city (30) | 5 | 0.8% / 7.6% (under 1 min) | 1 / 2 |
| NC suburban (28) | 9 | 5.8% / 13.6% (2.4 min) | 2 / 4 |
| NC highway (26) | 11 | 0.4% / 2.8% | 2 / 6 |
| NC cross-state (23) | 15 | 0.7% / 2.9% (7.7 min) | 2 / 10 |
| 49 national | 23 | 0.3% / 4.6% (largest 7 min on an 835 km trip) | 2 / 6 |

- Every calm route came from the full-strength search; the half and quarter strengths were never needed on these trips.
- The cap held: no route went over `min(20%, 8 minutes)`.
- Most calm routes come from avoiding highway merges, then left turns across traffic. A city trip rarely has one: either the fastest has none, or every other way is slower than the cap.
- 24 of 48 national and 67 of 107 NC trips stay on the fastest. Whether that is too few calm routes for a Beginner is for the test drive: the knobs are `CalmParams`.

Note: the 107 + 49 runs above were made before the 5-hour limit below was added, so any of them whose fastest route is over 5 hours would now return the fastest with `too_long`.

## Cost: a long trip on graph cells

On a whole-country join the second and third searches are expensive. Two 670 km to 1,150 km trips, release build on the Mac, plain against `--calm`:

| Trip | Plain peak memory, time | Calm peak memory, time |
|---|---|---|
| `metro-to-metro-044` (1,148 km) | 3,112 MB, 27 s | 3,225 MB, 24 s |
| `metro-to-metro-128` (671 km), three runs | 2,445 to 2,949 MB, 21 to 32 s | 4,691 to 5,648 MB, 39 to 46 s |

The calm run of 128 also loaded 91 cells instead of 79 (one more fetch round). So the engine makes **no calm search when the fastest route takes over 5 hours** (`max_fastest_s`, reason `too_long`); the 5 h value is my guess. Not measured on a phone: the cell routing there is already the open memory problem (NAV-26), and a Beginner's trip of 1 to 5 hours with calm is the case to measure next.

## Not done here, on purpose
- Screens: the route card, the choice between the calm and the fastest route. The data is `route.tradeoff` (`summary` is one sentence for the card) and `routes[1]` is the fastest. `RouteModel.calmTradeoff` is there for the redesign to read.
- Reroutes while driving stay the ordinary search (the app asks for calm only when planning).
- Trips with stops, and trucks, get the ordinary route.
- Changing the Driving help level while a trip is on screen does not re-plan it; the next plan uses the new level.
- With calm on, the app's usual three alternatives are replaced by the one other route (the fastest).

**Tech lead change before merge:** the limit is now **2 hours** (`max_fastest_s` 7,200), not the 5 hours the builder guessed. On the 671 km trip the calm search took about twice the memory of the plain one, which on a phone could end the app; Beginner trips are mostly short, and the limit can be raised once the memory of a calm search is measured on an iPhone. The 107 + 49 results above were made with the earlier limits.

**Later:** the limit is now 72 hours; memory measured with the app's long-trip settings is in [ND-6b.md](ND-6b.md).
