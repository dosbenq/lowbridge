# Prefer my usual roads

When the way the driver usually drives a trip is only a few minutes slower than the fastest, it is planned first, with the fastest beside it.

## What the engine is given

`options.usual`: junction context -> the choice usually made there, from the history kept on the phone (horizon.md, LB-048).
The app sends a junction only when it was left that way at least 4 times and in at least 70 % of the visits
(`DrivingHistory.usualWays`). The keys are OpenStreetMap ids and compass sectors (`JunctionKeys.swift`), so they mean the same on a
region graph and on a join of cells.

## Rules (`UsualWays.swift`, `UsualParams`)

1. The route is found as usual. Only when it leaves a known junction some other way than usual does the engine search again, with a
   cost of 600 s (then 210 s) on doing so. That cost steers the choice and is never part of a reported time.
2. The second route is taken only if all of these hold:
   - it is at most 15 % slower than the fastest, never more than 5 minutes (and 2 minutes is allowed on any trip);
   - it leaves fewer known junctions another way, and turns back on itself no more often;
   - of the junctions on the part that differs, at least 80 % are left the usual way, and there are at least 3 such junctions. This
     keeps out a detour made only to get round the cost, which runs over roads the driver does not know.
3. `route` and `routes[0]` are then the usual way, `routes[1]` the fastest, and `route.usual` says what it costs.

Not applied: ends more than 100 km apart, Beginner (`calm`), "Avoid hard lefts", heavy trucks, `intersection_costs: false`. With stops,
the straight line between the two ends decides the 100 km limit, and the alternatives of a plain request are unchanged when the usual
way is not taken.

## App

Sent when planning, not for a reroute while driving: going off route gives the ordinary fastest route. A live-traffic check while on the
usual way does not count the minutes it was chosen with as a saving (`TrafficRerouter.decide(accepted_s:)`). The route card says
"Your usual way". Settings > Privacy and history has the switch "Prefer my usual roads" (on) and "Clear learned turns".

## Limits

- A habit is per junction, not per destination: where trips to different places share a junction, only a clear favourite counts.
- Only drives with guidance running are learned, so a new install changes nothing for the first four drives of a road.
- A trip whose route leaves a known junction another way can take up to two more searches.
