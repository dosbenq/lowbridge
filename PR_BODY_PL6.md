<!-- claude-projects-attribution: {"github_login":"dosbenq"} -->
_Requested by **Aditya** · [project thread](https://claude.ai/code/project/chan_0133Q1MsRbkvzimXoTxexWm7?thread=cmsg_0133Q1MsRbkvzimXoTxexWm7NPfo3F3Z5Z1keX9JdABwtY)_

PL-6: corridor stops by category, built on search along route instead of a second copy.

- `AlongRoute.corridorStops(route:category:...)` returns stops of a kind (`fuel`, `food`, `lodging`, `rest`, `attraction`, `ev_charging`, or any stop category/phrase) within the corridor, in driving order, each with `distance_along_route_m` and the detour estimate (`detour_real_min`). Groups of several categories ("food") are merged.
- `stopsAlongRoute` gets a last parameter `order: StopOrder = .detour`; the default is unchanged, so search along route behaves as before and the trip planner (which already calls `AlongRoute`) shares the same code.
- New search-only categories `rest_area` and `attraction` in `StopCategories.travel` (not in the closed `StopCategories.all`, so the trip request enum is unchanged).
- Contract: `docs/interfaces/corridor_stops.md`; note added to `along_route.md`.
- Not done: parks (`leisure`) are not in the index tags, and the Overture mapping has no attraction/rest entries, so those categories find OSM places for now (documented under Limits).
- No new Swift package, so the CI list is unchanged.

Tests: `swift test` in app/AlongRoute (13, incl. 6 new), app/TripPlanner (23), app/Places (15), app/Search (new category test passes; the real-index latency tests are load-sensitive and failed on a heavily loaded machine), pytest for stop categories and Overture mapping (12).

🤖 Generated with [Claude Code](https://claude.com/claude-code)
