# NAV-1b: setting off on a long trip before it is planned to the end

**On a long trip the driver can set off after 6 to 13 MB, about 10 s at 20 Mbit/s, while the rest is planned. Before, New York to Los Angeles had nothing to show until everything was read (349 MB, over 3 minutes at that rate).** Simulator and Mac only; no iPhone and no real LTE.

## What changed

- **First stretch** (`CellFirstStretch.swift`). The highway skeleton in the app knows the way as a whole before anything is downloaded. The local cells at the start and under the first 60 km or so of that way give a real route, with turns and lanes, to a point on it.
  The app shows it with "About 39 h 41 min", an enabled Start and "Planning the rest of the trip: 25 of about 133 MB". The whole route takes its place when it is ready, also while driving.
  For trips of 150 km and more in a straight line to the first stop that start now (not with a departure time set). The cards and tags of the route choice, tolls and "Save this trip" wait for the whole route.
- **Loading:** the next cells are on their way while the last ones are decoded (they used to wait for each other).
- **Alternatives over 400 km** (there were none), when the cells they need are at most 150 MB together. They are looked for on roads that a trip up to 15 % longer can use, at most 1.5 million of them away from the best route: small roads go first, then the 15 % is cut. Alternatives that take over 15 % longer are not shown.
  The coast-to-coast trips are over the 150 MB: there they took the app to 946 MB and downloaded about 200 MB a second time, because the cells had left the phone's cache.
- **Fixed:** the skeleton's way stopped at links so short that they take 0.0 s, for example 27 km out of San Francisco. Routes were right, but planning began with fewer cells than it could have.

## The first stretch against the whole route

`lowbridge-cells stretch`, cells on disk, on the 24 trips of `tests/nav/long-trips.json` and on 18 of them backwards (the others are pairs already):

| | 24 trips | 18 backwards |
|---|---|---|
| Trips that get one | 24 | 18 |
| Read, median and most | 6.1 and 13.0 MB | 5.9 and 11.3 MB |
| Time to compute, median and most | 0.8 and 2.0 s | 1.1 and 2.5 s |
| Lies on the whole route (all but its last 1.5 km) | 22 | 16 |
| Estimate of the whole trip's time | 13 % low to 2 % high | 11 % low to 3 % high |

**Four of the 42 leave another way.** Followed to the end of the stretch, that costs 33 min of 20.7 h (Marfa to Hazard), 5 min (Salt Lake City to Phoenix), 4 min (Denver to Chicago) and 2 min (Denver to Miami). The whole route replaces the stretch as soon as it is ready, so the driver pays this in full only when the connection is lost right after the start.
The way comes from the highway network alone. It counts ordinary highways 10 % above their least time, for signals and towns; that was chosen on the 24 trips, where it put El Paso to Billings on the right way, and changed nothing for the 18.

## In the app, nothing cached

iPhone 17 Pro simulator, iOS 27.2, Release, a new install for each trip. Cells come through `scripts/nav/slow_proxy.py` at 20 Mbit/s with 60 ms per request; the map loads at full speed. "Set off" is from the request to the first stretch in the app.

| Trip | Set off after | Read by then | Whole route after | Read | Peak memory of the app | Mac load (1 min) |
|---|---|---|---|---|---|---|
| Chicago to St Louis, 300 mi | 9.8 s | 9.5 MB | 31 s | 27 MB | 293 MB | 237 |
| Chicago to Denver, 1,000 mi | 7.7 s | 8.3 MB | 36 s | 42 MB | 344 MB | 69 |
| New York to Los Angeles, 2,790 mi | 7.5 s | 8.0 MB | 200 s | 341 MB | 759 MB | 13 |

The Mac was busy, so the seconds are indicative. At the Mac's own rate (145 to 245 Mbit/s), before `main`'s new arrival times: set off after 4.9, 2.5 and 2.2 s.
These runs are from before the 10 % above, which changes the way chosen and not how much is read.

## Setting off before the plan is done

New York to Los Angeles at 20 Mbit/s, Start pressed as soon as it can be, the simulated car moving at 14 m/s:
- **Along the route:** Start was possible after 9.2 s. Guidance ran for 4 minutes on the first stretch; then the whole route replaced it while the car was moving. No crash, and no turn missed in the log.
- **Another way (north through Manhattan):** off the first stretch the whole trip was planned again from where the car was (170 s). A second reroute then had to plan again (170 s), because roads had left the cache; the ones after it took 0.5 s on the loaded roads.

This drive first crashed the app each time. The cause was in the offline downloads on `main`, in Release builds only, and was fixed in #362.

### When the whole route may take over

The two ways can part. The whole route takes over while driving only when they stay together for at least **300 m or 25 s at the current speed**, whichever is longer (`RouteSwitch.swift`, unit tested at 30 and 70 mph). Else the early route is kept. Once the car is past the parting,
the trip is planned again from the car, in about 0.5 s on the roads already loaded, and the same rule is asked again.

Driven in the app on the final code, on the Marfa to Hazard trip, starting shortly before the point where the ways part; the car always follows the early way:

| Start | Speed | Whole route ready | What the app did |
|---|---|---|---|
| 0.9 km before | 13 m/s | with about 360 m to go (325 needed) | took over |
| 1.2 km before | 13 m/s | earlier | took over |
| 1.2 km before | 29 m/s | 611 m before the parting (725 needed) | kept the early route; then turned down new routes that parted in 58 m and 17 m; took over with one that went on from the car, 34 s after the first |

### When the rest cannot be planned

Guidance goes on on the first stretch. The panel says so, with "about" on the times: "Only the first 42 mi of the trip are planned. No connection for the rest; trying again." With no connection it tries every 15 s; after a refusal after 30, 60, 120, 240 and then every 300 s, each time from where the car is.
**Driven:** connection cut right after Start in New York, back after about 70 s. It tried six times, then planned the trip from further along (191 s at 20 Mbit/s) and took over while moving.

## Alternatives over 400 km

`lowbridge-cells longalts` on the 24 trips:
- **16 trips look for them, and 14 get 1 to 3.** They read 0 to 25 MB more and take up to 15 s (7 s on a quieter Mac). The engine's peak is at most 612 MB (Marfa to Hazard).
- 8 trips are over the 150 MB: both ways of Seattle to Miami and of New York to Los Angeles, Seattle to Atlanta, Miami to Denver, New York to New Orleans, Bangor to Jacksonville.
- The app then leaves out those that run outside the loaded cells: on Chicago to Denver and Chicago to St Louis it showed 1.

## Checks

On the merged code (engine as of c6387d5, with `main` up to #364):

| Against `main`'s own planner | Same route, time and guidance |
|---|---|
| 49 national trips of `scripts/nav/us_sanity.py` (`--limit 49`), and the 7 it runs backwards | 56 of 56 (one of them is refused by both) |
| 24 long trips and 25 with stops or avoided roads (`tests/nav`) | 49 of 49 |

- **North Carolina, 100 km and more, against the whole NC graph: 148 of 148 the same.**
- The engine package tests pass, and the app builds (Release, simulator). After the gates `main` was merged up to #371; none of that changes an engine file. Built again on 5def836, and the drives of the two sections above are on that build.
- The slow runs are from just before #363 and #364 were merged. The drives, the first stretches of the 24 trips and the alternatives were run on the merged code.

## Known issues

- **Long trips read more since the new arrival times (#350); this is on `main` and not from this branch** (#365). New York to Los Angeles reads 349 MB, it was 157; the 24 trips together read 26 % more. The routes are right; the extra roads are read to rule them out.
- **"Roads for the rest of this trip are on your phone" can be wrong** when a trip needs more than the 300 MB cache, as New York to Los Angeles now does: cells of the trip were dropped and downloaded again, and the message came while only the first 86 km were stored without a gap. Also #365.

## What is not done

- **No iPhone and no real LTE.** The slow runs are a rate limit on this Mac, with no loss and no changing signal.
- A refusal of the rest of the trip was not produced in the app, only its waits are unit tested. The message "The whole trip is planned. It takes over after the next turns" was not seen on a screenshot.
- The rest of the way is not drawn on the map until it is planned.
- CarPlay was not looked at.
- An alternative's time is a little low: its junctions away from the best route miss their small roads.
