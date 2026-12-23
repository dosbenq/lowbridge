# NAV-12: tolls and costs (US-16)

**Done for the three test trips, with limits.** Every route now says whether it has tolls and where; the route card shows an estimate range (fuel plus tolls) and an
**Avoid tolls** switch; the estimate covers **8 states by rate, 3 by named facility** and says "no rate" for the rest instead of guessing.
No US cell needed rebuilding: the toll flag (edge flag bit 3, OSM `toll=yes`) was already in the cells.

## What changed

| Where | Change |
|---|---|
| Engine, `Tolls.swift`, route.md 1.13 | `route.tolls = {has_toll, length_m, segments[]}`. A segment is a run of toll edges (under 400 m of other road between them is one run) with `name`, `ref`, `kind` (`road`, or `bridge` / `tunnel`), `from_m`, `length_m`, start and end point, first way id. `[]` means toll-free; absent means an engine older than 1.13. Also on every alternative and joined over waypoint legs. |
| `app/TripCost`, `TollEstimate.swift`, `toll_rates.json`, `us_states.json` | `TollEstimator` (state from Census outlines, then named facility, then state per-mile or crossing range), `RouteCostLine` (existing `TripCost` fuel plus the toll range). `TripCost.estimate` is unchanged and still says tolls are not included. |
| App, `TollCostCard.swift` (new), 2 lines in `RoutePanel.swift`, `project.pbxproj` | A card under the route summary: "Tolls on this route" or "No tolls", where, the cost line, and the **Avoid tolls** switch (the same saved setting as the vehicle menu, it re-routes). Each alternative card also says Tolls / No tolls. |

## The three trips (US cells, built 2026-12-15, engine `lowbridge-cells route`, default options, alternatives off; the Mac was at load average above 600 so times are not meaningful)

Expected toll facilities, written down before reading the output (from the operators' road lists): Durham to Richmond by I-85 and I-95 has no toll road on the way; only the
Richmond expressways at the downtown end are tolled. New York to Boston by I-95 and I-90: a Triborough/RFK crossing, the New England Thruway plaza in Westchester, the Massachusetts Turnpike.
Chicago to Milwaukee by I-94: the Illinois Tollway Tri-State (Edens Spur, I-94).

| Trip | Route | Tolls found | Estimate shown | Avoid tolls |
|---|---|---|---|---|
| Durham to Richmond | 150.2 mi, 137 min | Downtown Expressway (VA 195), 0.6 mi, a bridge | Fuel about $21 · tolls $0.90-$2.00 | rerouted: 150.6 mi, 138 min, toll-free (+1 min) |
| New York (Times Sq) to Boston | 211.4 mi, 219 min | Robert F. Kennedy Bridge 1.0 mi; New England Thruway (I-95) 4.0 mi; Massachusetts Turnpike (I-90) 12.9 and 39.3 mi | Fuel about $30 · tolls $7.46-$12, plus tolls on 2 roads with no rate (the bridge only; Thruway and Mass Pike are unpriced) | rerouted: 229.2 mi, 241 min, toll-free (+22 min) |
| Chicago to Milwaukee | 92.1 mi, 91 min | Tri-State Tollway (I-94) 20.2 and 8.3 mi, both in Illinois | Fuel about $13 · tolls about $2-$4 | rerouted: 89.0 mi, 92 min, toll-free (+1 min) |

All three match the expected facilities. The Chicago estimate is a per-mile average over 28.5 mi: a real trip pays plaza tolls, so read it as a rough range.
Fuel uses the existing assumed default (25 mpg, $3.50 a gallon) and the card says so; the vehicle profile has no fuel economy yet.
Raw responses: `data/nav12/` (not committed). Tests that pin these numbers: `TollEstimateTests.testTheThreeTripsFromTheCells`.

**"None avoidable".** Avoid tolls is a preference in the engine (a penalty, not a ban). When a route still has tolls, the engine warns `toll_not_avoided` and the card says
"No toll-free route was found, so this one still has tolls". That path is tested on a fixture graph (`TollsTests`); none of the three trips needed it. Whether the
joined cell graph hides a toll-free route that exists elsewhere in the US was not measured; the wording says "was found", not "exists".

## The route card in the app (UI test on a simulator)

`TollsUITests.testAvoidTollsRerouteOnTheRouteCard` (app/Lowbridge/UITests, run with `app/scripts/ui_tests.sh -only-testing:LowbridgeUITests/TollsUITests`, needs the network for the US cells; voice muted; passed in 104 s): Chicago to Milwaukee planned from the cells shows
"Tolls on this route", the Tri-State Tollway, the cost line and 92 mi; switching **Avoid tolls** on the card re-routes to "No tolls", "Toll-free route.", 89 mi, 1 h 32 min.
Screenshots: `results/nav/img/nav12-tolls-before.jpg` and `nav12-tolls-avoided.jpg`.

## Data coverage, 51 rows (state of the bundled table, researched 2026-12-22)

Low is the cheapest way to pay (transponder, off-peak), high the dearest (plate or mail, peak); 2-axle car; USD.

| State | Status | Table | Source |
|---|---|---|---|
| AL | not researched | toll stretches are still reported; no estimate | |
| AK | not researched | toll stretches are still reported; no estimate | |
| AZ | not researched | toll stretches are still reported; no estimate | |
| AR | not researched | toll stretches are still reported; no estimate | |
| CA | state rate | flat 8.50 (Bay Area state bridges) + Golden Gate 10.25-11.25 by name | MTC / Bay Area Toll Authority and Golden Gate Bridge District, 2026 |
| CO | researched, no usable figure | E-470 is per plaza (2.60-4.60 ExpressToll to plate), plaza count unknown from the route: unpriced | |
| CT | not researched | toll stretches are still reported; no estimate | |
| DE | researched, no usable figure | only a search summary (I-95 $5, SR 1 $1.50-$2.50): not used | |
| DC | not researched | toll stretches are still reported; no estimate | |
| FL | state rate | per mile 0.072-0.0905 (Florida's Turnpike mainline only) | Florida's Turnpike Appendix A, Dec 2025 |
| GA | researched, no usable figure | Peach Pass minimum $0.10 a mile only, no cap: unpriced | |
| HI | not researched | toll stretches are still reported; no estimate | |
| ID | not researched | toll stretches are still reported; no estimate | |
| IL | state rate | per mile 0.07-0.14 (Illinois Tollway; rises 2027-01-01) | WBEZ, 2026-08 (news report of the Tollway's figure) |
| IN | researched, no usable figure | official page returned 403: unpriced | |
| IA | not researched | toll stretches are still reported; no estimate | |
| KS | not researched | toll stretches are still reported; no estimate | |
| KY | not researched | toll stretches are still reported; no estimate | |
| LA | not researched | toll stretches are still reported; no estimate | |
| ME | not researched | toll stretches are still reported; no estimate | |
| MD | researched, no usable figure | MDTA page read but dated 2021 (stale, a low bound): not used | |
| MA | researched, no usable figure | no rate page could be read (Mass Pike, tunnels): unpriced | |
| MI | not researched | toll stretches are still reported; no estimate | |
| MN | not researched | toll stretches are still reported; no estimate | |
| MS | not researched | toll stretches are still reported; no estimate | |
| MO | not researched | toll stretches are still reported; no estimate | |
| MT | not researched | toll stretches are still reported; no estimate | |
| NE | not researched | toll stretches are still reported; no estimate | |
| NV | not researched | toll stretches are still reported; no estimate | |
| NH | not researched | toll stretches are still reported; no estimate | |
| NJ | named facilities only | Port Authority crossings 14.73-23 by name (NY-bound). NJ Turnpike (21.88 full length peak, mileage not in the source) and Garden State Parkway ($2.25 a barrier) found but not turned into a range: unpriced | see Sources |
| NM | not researched | toll stretches are still reported; no estimate | |
| NY | state rate | per mile 0.049-0.086 (Thruway ticket system); MTA crossings 7.46-12.03 by name | Thruway toll adjustment page; MTA tolls page, 2026 |
| NC | state rate | per mile 0.15-0.46 (Monroe and Triangle Expressways) | NC Turnpike Authority annual report, 2026 |
| ND | not researched | toll stretches are still reported; no estimate | |
| OH | state rate | per mile 0.073-0.106 (Ohio Turnpike class 1) | Spectrum News on the 2026 schedule |
| OK | not researched | toll stretches are still reported; no estimate | |
| OR | not researched | toll stretches are still reported; no estimate | |
| PA | state rate | per mile 0.073-0.146 (PA Turnpike; segment fee not counted) | CBS Pittsburgh on the 2026 schedule |
| RI | not researched | toll stretches are still reported; no estimate | |
| SC | not researched | toll stretches are still reported; no estimate | |
| SD | not researched | toll stretches are still reported; no estimate | |
| TN | not researched | toll stretches are still reported; no estimate | |
| TX | state rate | per mile 0.22-0.44 (NTTA only) | KETR on NTTA 2025; plate = about 2x per Fox 4 |
| UT | not researched | toll stretches are still reported; no estimate | |
| VT | not researched | toll stretches are still reported; no estimate | |
| VA | named facilities only | Richmond Downtown Expressway/Powhite 0.90-2.00; Elizabeth River tunnels 2.42-8.23; Dulles Toll Road 4.00-5.60; Chesapeake Bay Bridge-Tunnel 16-21 (all by name). I-95/395/495 Express Lanes are dynamic: no agency min/max, unpriced | see Sources |
| WA | named facilities only | SR 520 bridge 1.35-6.90 by name; Tacoma Narrows no data | see Sources |
| WV | not researched | toll stretches are still reported; no estimate | |
| WI | not researched | toll stretches are still reported; no estimate | |
| WY | not researched | toll stretches are still reported; no estimate | |

Sources (read 2026-12-22; URLs are in `toll_rates.json` per entry). The FHWA "Toll Facilities in the United States" report was the first choice but fhwa.dot.gov did not answer from this
network (timeouts), so no FHWA figure is used and its licence was not read. Every rate is a figure published by the operator or reported by news citing the operator; where only news
carried it (Illinois, Ohio, Pennsylvania, Texas, Port Authority, Elizabeth River) the table says so. Agency pages showed no reuse licence; the table stores the facts (numbers, year,
URL), not their documents. US state outlines: US Census Bureau cartographic boundary file `cb_2022_us_state_20m`, a US government work (public domain), reduced by `scripts/nav/build_us_states.py`.

## What is not done

- **No exact prices, no E-ZPass/SunPass/I-PASS awareness.** The range spans transponder to plate; the app does not know which the driver has.
- **Unpriced roads:** Massachusetts, New Jersey, Maryland, Indiana, Delaware, Colorado, Georgia and all unresearched states show the toll and where, but the money line says "no rate". The New York to Boston total is therefore only the bridge.
- **Dynamic express lanes** (Virginia, Georgia, Colorado, California) cannot be given a range from published data; they appear only if OSM tags them `toll=yes`.
- **OSM tag limits:** only `toll=yes` is read (not `toll:motorcar`, not HOT lanes without it); a toll tagged on only some ways of a road shows as separate segments (Mass Pike above), and the per-mile range then covers only the tagged part.
- Per-mile ranges treat a plaza-based road as a per-mile rate; a short trip on a long road may be off in either direction. The Illinois figures change on 2027-01-01.
- Truck rates: all figures are for a 2-axle car. On truck and other non-car profiles the card shows that the route has tolls and where, no price and no fuel line, and says truck toll rates aren't available yet.
- Fuel uses an assumed 25 mpg and $3.50; reading the vehicle's economy and a local price is not wired.
- Not measured: toll-edge kilometres per state from the cells (a coverage check against the table), and 
- A Mass Pike tag gap suggests OSM `toll=yes` is incomplete on some roads; not checked beyond the three trips.
