# Hard turns and the calm route (`options.calm`)

**Status: v1** (ND-5 and ND-6; [route.md](route.md) 1.16). Code: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/CalmRoutes.swift`, with the
turn model in `TurnCosts.swift`. For the new-driver setting (levels Proficient, New to US driving, Beginner; [the cue script](../product/new-driver-cues.md)).
Only the Beginner level asks for the calm route. Proficient and New to US driving get the routes they always did.

## What counts as hard (ND-5)

Marked on every route made with turn costs (the default), from the same bearings and road classes the search charges turns for:

| Kind | Meaning |
|---|---|
| `left_across_traffic` | A turn of 45 degrees or more to the left (to the right in left-hand traffic) at a junction, out of a road that also carries oncoming traffic, not on a roundabout. A left out of a one-way road crosses nothing and is not marked. |
| `merge` | A ramp (link road) that joins a motorway or trunk road. |
| `large_intersection` | A turn of 45 degrees or more between two primary-or-larger roads (neither a ramp). |

`route.hard_turns` lists them with their place on the route; the maneuver they belong to carries the same kinds in `hard`. A hard turn can have
no maneuver (a ramp that joins a motorway often has no instruction of its own): then `maneuver_index` is `null` and `geometry_index` is where it is.

What this does **not** know, because the map does not: whether a signal has a protected green arrow, how many lanes there are to cross, and whether a
junction is busy. "Large intersection" means two big roads meeting, nothing more; a wide junction of two ordinary streets is not marked. The voice and
card wording for these (and "if the map doesn't know, say what to look for") stay in the cue script.

## The calm route (ND-6)

With `options.calm` the engine routes the trip as usual (the fastest), then again with heavier costs on exactly the things above, and keeps the second
route only if it has **fewer hard turns** and takes **no more than the cap** longer than the fastest. The cap starts at `min(20% of the fastest time, 8 minutes)`
(`CalmParams.max_extra_fraction`, `max_extra_s`), a first guess to tune.

Extra cost, steering the choice only (never part of a reported time; every duration is the ordinary model's), at full strength:

| Cost | Value | Where |
|---|---|---|
| left across traffic | +25 s on the oncoming-traffic term, tapered by angle (about +24 s at 90 degrees) | the turn table: `oncoming_penalty_s` of `IntersectionParams` plus `left_across_s` |
| ramp onto a motorway or trunk road | +60 s | `merge_s` |
| turn of 45 degrees or more between two big roads | +20 s | `large_intersection_s` |
| ramp | +30 s per km | `ramp_s_per_km` |
| motorway and trunk | +3 s per km | `big_road_s_per_km` |

If the full-strength route is over the cap, the engine tries half and then a quarter of those costs (`strengths`), and the first route inside the cap
with fewer hard turns wins. If none is, or the fastest route has no hard turn at all, the fastest comes back and `route.tradeoff` says why. A trip whose fastest route takes over 72 hours (`max_fastest_s`, longer than any drive in the contiguous US) gets no calm search (`too_long`). On a long trip the calm searches run once, after planning, on the roads the normal route loaded, so they cost time but load no more roads; with little memory free they are left out (`low_memory`, results/nav/ND-6b.md).

Response: `routes[0]` is the route to take (also `route`), `routes[1]` the fastest when that is a different route. `route.tradeoff` has the numbers
for the route card: `extra_s`, the counts on both routes, `fewer`, and a plain `summary` ("2 min longer, 3 fewer left turns across traffic"). Measured
differences only; no claim that the route is safe.

Limits: ignored with `waypoints` (trips with stops), `vehicle.hgv` and `intersection_costs: false`; `options.alternatives` is ignored when `calm` is on. On
a graph made from cells the router loads the roads the search reaches, so a calm search can make it fetch a few more cells (91 against 79 on one 670 km trip).

## Not done here

The screens (route card, the choice between calm and fastest) belong to the interface redesign. Reroutes while driving use the ordinary search.
