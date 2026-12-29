# Avoid hard lefts (`options.no_hard_lefts`)

A switch for any driver ("Avoid hard lefts", beside "Avoid highways"). Code: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/HardLefts.swift`;
screen text in `app/Guidance` (`HardLeftNote`). Off by default, and nothing changes while it is off.

## What counts

A left turn (a right turn in left-hand traffic) of 45 degrees or more, or a U-turn, **onto or across a big road** (trunk, primary or secondary, not a
ramp), at a junction where **the map shows no traffic light and no all-way stop**.

- "Across" means the turn crosses oncoming traffic: it leaves a two-way road, joins a two-way big road, or goes over to the other side of a divided road.
- A light or all-way stop within 40 m along a road belongs to the junction. A stop sign on every road into it counts as an all-way stop.
- Not counted: roundabouts, a road that bends while keeping its name and number, left turns from one one-way street into another.

This is a different list from the Beginner level's hard turns ([calm.md](calm.md)), which counts every left across oncoming traffic, lights or not.

## What the engine does

1. Routes as it would without the option (the Beginner level's calmer route included) and lists the hard lefts on it.
2. If there are any, searches again with a heavy cost on each (and on turning round, and on turning into a service road, so it does not cut through
   parking lots). The result is kept only if it has fewer hard lefts and takes at most the cap longer: a quarter of the fastest time, at least
   3 minutes and at most 10. Lighter costs are tried when the first result is too long. For a Beginner it may not add a highway merge.
3. All times reported are the ordinary ones; the extra costs only steer the choice.

`routes[0]` is the route to take; when it was changed, `routes[1]` is the fastest. `route.lefts` says what happened (`changed`, or `unchanged` with
`none_on_route`, `no_better_route`, `over_cap`, `too_long`, `low_memory`), and `unlit_lefts` on each route lists the ones it keeps.

Every request carries the option while it is on, reroutes while driving included. Ignored for heavy trucks and with `intersection_costs: false`.

## Limits

- The map misses some lights and all-way stops, so a listed turn may have one, and a light that was removed may still be mapped. The screen says
  what the map shows and never that a route has no hard left.
- How busy a road is, how many lanes it has and whether there is a centre turn lane are not looked at. A quiet rural secondary road counts.
- A left into the destination is seen only when the destination is off the road (a lot or driveway in the map).
- The caps and costs are first guesses. On the 50 Durham regression trips (27 car trips that route) 6 had such lefts, 8 in all; with the option
  one is left (into the destination), for 13 s to 2 min more.
- Not said during the drive yet, only before Start.
