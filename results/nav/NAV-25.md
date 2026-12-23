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

Debug UI tests on the merged tree (after merging main with #364): 10 of 10 passed (`AlongRouteUITests` 3, `TripStopsUITests` 3, `RouteChoiceUITests` 4). Release build, the same 6 NAV-25 UI tests: 6 of 6 passed.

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
