# NAV-1b: setting off on a long trip before it is planned to the end

@@SUM@@

## What changed

- **First stretch** (`CellFirstStretch.swift`). The highway skeleton in the app knows the way as a whole before anything is downloaded. The local cells at the start and under the first 60 km or so of that way give a real route, with turns and lanes, to a point on it.
  The app shows it with "About 39 h 41 min", an enabled Start and "Planning the rest of the trip: 25 of about 133 MB". The whole route takes its place when it is ready, also while driving.
  For trips of 150 km and more in a straight line to the first stop.
- **Loading:** the next cells are on their way while the last ones are decoded (they used to wait for each other).
- **Alternatives over 400 km** (there were none). They are looked for on roads that a trip up to 15 % longer can use, at most 1.5 million of them away from the best route: small roads go first, then the 15 % is cut. Alternatives that take over 15 % longer are not shown.
- **Fixed:** the skeleton's way stopped at links so short that they take 0.0 s, for example 27 km out of San Francisco. Routes were right, but planning began with fewer cells than it could have.

## The first stretch against the whole route

`lowbridge-cells stretch` on the 24 trips of `tests/nav/long-trips.json`, cells on disk:

| | |
|---|---|
| Trips that get one | 24 of 24 |
| Read | median 6.1 MB, most 13.0 MB |
| Time to compute | median 1.0 s, most 2.6 s |
| The stretch lies on the whole route (all but its last 1.5 km) | 22 of 24 |
| Estimate of the whole trip's time | at most 2.8 % off |

The two others: Marfa to Hazard parts from the whole route after 36 of 71 km, Salt Lake City to Phoenix 2 km before the end of the stretch. The driver then gets the whole route when it is ready, and a reroute if they are past the point where the two part.

## In the app, nothing cached

iPhone 17 Pro simulator, iOS 27.2, Release, a new install for each trip. "Shown after" is from the request to the route on the model; the screen follows within a frame or so.

@@APP@@

## Setting off before the plan is done

@@DRIVE@@

## Alternatives over 400 km

`lowbridge-cells longalts` on the 24 trips, before the 15 % limit on what is shown: each of the @@ALTN@@

## Checks

- The same 24 long trips and 148 North Carolina trips as NAV-1, on this code: **24 of 24 and 148 of 148 the same**, engine peak 480 MB over the 24. (The commit after that only drops slow alternatives and adds the debug flag.)
- @@CHK@@

## What is not done

- **No iPhone and no real LTE.** The slow runs are a rate limit on this Mac (`scripts/nav/slow_proxy.py`), with no loss and no changing signal.
- If the rest of a trip cannot be planned while driving (no connection), the app keeps guiding on the first stretch and tries again every 15 s. That was written but not tested.
- The rest of the way is not drawn on the map until it is planned.
- CarPlay shows the end of a first stretch as it shows any route's end. The plan should be there long before, but it was not looked at.
- An alternative's time is a little low: its junctions away from the best route miss their small roads.
