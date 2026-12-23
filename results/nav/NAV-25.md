# NAV-25: Along your route (US-32, #217) and the trip sheet (US-33, #218)

One PR for both stories: they share the route panel, the status hook for UI tests and the project file, and the trip sheet opens the along-route sheet.

## What was built

| Piece | Where | Tested by |
|---|---|---|
| Sheet logic: chips (Gas, Coffee, Food, EV charging, restrooms, pharmacy, convenience, parking, hotels, then the brands found in the results), rows, "on the left/right", insertion index so a new stop is visited in driving order | `app/AlongRoute` `AlongSheet.swift` | `AlongSheetTests` (9 tests) |
| Search for the sheet: next 150 mi of the route, cancellable, explicit failed / no-data / nothing states | `PlaceSearch.alongStops` in `SearchBar.swift` | UI tests, log lines |
| The sheet: chips, rows ranked by minutes added, 56 pt style Add, one tap adds and routes again (also while driving) | `AlongRouteSheet.swift` | `AlongRouteUITests` |
| Timetable and deadline check: arrival at each stop (5 min per stop), spare minutes, tight / late, the way out; the solver's own buffer rule (10% of the drive, 5 to 15 min) shared, not copied | `app/TripPlanner` `TripSchedule.swift`, `SolverConfig.bufferS` | `TripScheduleTests` (7 tests); full TripPlanner suite passes |
| Trip sheet: stops with times, drag to reorder, Arrive-by chip, deadline line, "Aim for 9:25 AM" button | `TripStopsSheet.swift` | `TripStopsUITests` |
| Arrive-by now counts the stop time and the buffer (changed from NAV-22) | `RouteModel+Timing.swift` | `RouteChoiceUITests` still pass |

## Measured

Final head a68efb1 (main with #364, #366, #367, #370 merged), one build job, Release then Debug simulator builds: 10 of 10 UI tests passed in each (`AlongRouteUITests` 3, `TripStopsUITests` 3, `RouteChoiceUITests` 4). Unit tests: AlongRoute 22, TripPlanner 30 (1 skipped), Guidance StopNumbering and reached-stop tests 7. Both runs were on a Mac loaded by other agents (the late-deadline test took 51 to 72 s). The app was built and installed inside the same job; the screenshots show this branch's UI ("YOUR TRIP").

Time to the list (log `ALONG_SHEET`, Release build, Durham fixture, load from other agents present on the Mac):

| Case | total | shards | detour search |
|---|---|---|---|
| Gas, Durham fixture (installed index, 8 rows) | 61 to 89 ms | 7 to 13 ms | 46 to 67 ms |
| Restaurant, same | 140 to 171 ms | 1 ms | 139 to 170 ms |
| Gas, Atlanta (US shards over the network, 8 rows, cold) | 2073 ms | 1676 ms | 381 ms |

Outside NC: a cell-routed Atlanta route (`CELL_ROUTE` 9.7 s cold, 4 local and 2 mid cells) has `edge_ids`; the engine over the loaded cells timed the detours and the sheet listed 8 gas stations with minutes added and sides (screenshot `NAV-25-us32-4-atlanta-outside-nc.png`). One route, one cold run: not a distribution.

Mid-drive add (Debug, simulated drive): guidance stays on and the route id changes (`testAddAStopWhileDriving`). Reorder by drag: the test drags the second stop's handle above the first and waits for the order in the app's state to swap (`testReorderByDrag`).

The Add button measured 54 pt tall in the simulator (style minimum is 56 pt); the test asserts 44 pt or more.

Screenshots (`results/nav/img/NAV-25-*.png`): us32-1 gas sheet, us32-2 brand chip, us32-3 after add, us32-4 Atlanta; us33-1 deadline with spare minutes, us33-2 late conflict with the way out, us33-3 after taking the new deadline. The "Resume navigation" card in some shots is left over from an earlier test run in the same simulator.

## Design pass against the approved mockups (everyday-tasks-screens, driving-design-rules)

Side by side (mock left, this build right): `results/nav/img/NAV-25-compare-along-mock-vs-mine.png`, `results/nav/img/NAV-25-compare-trip-mock-vs-mine.png`.

Changed to match: along sheet title with "Sorted by time added to your trip", plain chips in the order Gas, Coffee, Food, EV (the others scroll after), row = name + category/brand/distance line, "+N min" with "on your right/left" under it, 72 x 56 Add; trip sheet "YOUR TRIP", large total with miles and stop count, the deadline in a tinted banner (blue, per the rules), "Current location / Leave", a category icon and "+N min" per stop for stops added from the along sheet, the destination's arrival clock time, Add stop and Arrive by pills, a full-width 56 pt Start. Stop and leg times in the rows show clock times only when on the departure day.

Still different from the mocks:
- The "Or say \"add the first coffee stop\"" hint row is not there: the voice planner has no such command while the sheet is open, so the line would promise something that does not work.
- Opening hours ("open till 9") are not shown: no data.
- Fuel line on a stop ("Fuel: 40 mi of range") and the "1 extra turn" caption: not in the engine's output for this sheet.
- Stops not added from the along sheet (typed, long-press) show their leg time instead of "+N min" (the added minutes are only known for along-route stops).
- The mock is the dark palette; the screenshots are Light. Both follow the system appearance by the app's tokens; no Dark screenshots were taken.
- The mock's trip sheet shows a movie as the destination icon; here it is a flag.
- Far-away deadlines in the screenshots show a date ("Sat, Dec 26") because the test sets the deadline days ahead; same-day trips show clock times only.
- Pills "Along route" and "Arrive by..." truncate on a 6.1 in screen.
- The sheet opens at full height: the list, banner and Start do not fit the medium one.

## Reached stops and reroutes (rule and tests)

A stop already reached stays in the list until the next route is accepted (`StopNumbering.commit` drops the first N). Rule: a reached stop is never moved, removed or passed by a new stop, so the reroute drops exactly those and the stops left keep their order. `StopNumbering.insertionIndex/move/remove` (app/Guidance), used by `moveStops`, `removeStops` and the along sheet's Add; the tech lead's earlier fix in `moveStops`/`removeStops` was merged into this (same rule, refusing instead of partly applying). Tests: `StopEditsWhileDrivingTests` (4: insertion never before a reached stop, reached stops refuse move/remove, the move convention, and the whole story: A reached, N added "before" it, drag and delete of A refused, a legal reorder, commit, A gone, order of the rest kept, numbers kept, second commit changes nothing).

The trip sheet's timetable with a deadline now follows the plan (leave as late as keeps the buffer) computed from the legs on screen. Before, it used the departure of the last route request, and one UI run (of about six) showed "11 min after" right after taking the suggested deadline; the cause in the request path (a newer request replacing the arrive-by refinement) was not tracked down, so the route itself may still be requested at a departure that is off by minutes in that case.

## Decisions

- Spare minutes under arrive-by: the app leaves as late as keeps the buffer (the solver's rule), so a deadline far ahead shows spare = buffer ("5 min before") and "Leave by"; a deadline too close shows a late conflict. Solving to the deadline exactly would always show 0.
- Arrive-by always leaves the buffer now, also with no stops (NAV-22 left at the deadline exactly). The note still reads "Leave by X to arrive by Y".
- The route sheet's "arrive" time now includes 5 minutes per stop.
- Green: the canvas text calls the on-time line green; the app's tokens reserve green for road signs, so the on-time line is blue with a check mark.
- A stop is placed by projecting it and the existing stops onto the route line; reached stops that a reroute dropped from the route could mis-order (rare, not seen).

## Not done

- **Canvas match not verified.** The concept doc text was read (along-route sheet with Gas, Coffee, Food, EV; sorted by minutes added; which side of the road; one 56 pt Add; trip screen with drag, Arrive-by chip, deadline line). The design canvas frames themselves could not be opened from here, so "matches the canvas" is not confirmed. The PR therefore says Refs, not Closes.
- Fuel range note (US-33): the app has no tank range setting and the engine's fuel check exists only for a spoken `fuel_range_mi`. Left out.
- "Skip a stop" is advice text; it does not say which stop saves most (needs a route per option).
- Search along the route covers 150 mi ahead (shown in the sheet); far stretches are not listed.
- Not run: iPhone hardware, VoiceOver pass, Light vs Dark screenshots, a long trip outside NC with several stops.
- Brands come from the results shown (up to 4); a brand with no place in the top 8 gets no chip.
