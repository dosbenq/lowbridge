# Arrive on the right side (`options.arrive_curb_side`)

The route ends with the destination on the driver's side of the road, so the last move is not a turn across traffic. Code:
`engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/CurbSide.swift`. The app sends the option with every car route; there is no switch.

## When the side matters

All of these, for the road the destination (or stop) is snapped to:

- two-way (a divided road needs nothing: the nearer side of it is already the destination's side);
- wide: trunk, primary or secondary, or four lanes or more in both directions together;
- the destination is 6 to 120 m from the middle of it, and not within 20 m of a junction;
- the route arrives with the destination on the far side and is at least 400 m long.

"Far side" is the left in right-hand traffic and the right in left-hand traffic.

## What the engine does

1. Routes as it would without the option (with the calmer route and "Avoid hard lefts" where asked).
2. Searches again, only over the last 2.5 km, with the far direction of the destination's road closed.
3. Keeps the result only if it adds at most a quarter of the route's time (never less than 1 minute or more than 2 allowed) and at most
   1.6 km, and has no more U-turns, hard lefts ([hard-lefts.md](hard-lefts.md)), turns into service roads or ways onto a freeway than the
   stretch it replaces.

A changed route has `route.curb.extra_s`; times are the ordinary ones. The route screen says so in one line. Ignored for heavy trucks and with
`intersection_costs: false`. Stops are arrived at the same way.

## Limits

- A destination whose nearest road is a driveway or parking aisle gets nothing: the turn into the lot is not looked at (with "Avoid hard lefts"
  on, a left into it from a big road is).
- Only the destination point is known, not the entrance. A large place whose entrance is on another street may be sent round for nothing, inside
  the limits above.
- A centre turn lane makes the left easier and is not looked at.
- If the car is already on the destination's road with no earlier place to turn off, the route is left as it is.
- The caps are first guesses; nothing here has been driven.
