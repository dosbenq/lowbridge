# NAV-18: legal routes refused (#340 trucks, #341 destination-only)

**#341 was an engine bug and is fixed. The four truck refusals of #340 are correct for the tags in the data: each trip starts or ends on, or closed in by, roads the truck may not use. There is no unit-parsing bug. The error now says which end and which limit.**
No cell format, builder or cell content change. Nothing was uploaded.

All runs: US cells `us-20261215-v1`, corridor rule `auto,end4,pop30` (the app's), departure 2026-12-16 10:00 -05:00, the NAV-7 truck (4.11 m, 2.59 m, 21.9 m, 36,287 kg, 5 axles).

## #340: four truck trips

Reproduced on unmodified main: 4 of 4 `no_legal_route`. The tags around each end were read from the OSM extracts the cells were built from.

| Trip | End that is closed in | Tags there | Stored limit | Evidence that only the end is the problem |
|---|---|---|---|---|
| truck-highway-008 Albuquerque to Denver | origin: on an untagged one-way bridge (way 159340803) of Paseo del Norte, NM 423; the road it runs into is limited | `maxweight:hgv=5 st` (way 159340805 and the next ones) | 4.53 t | origin moved to (35.1700, -106.6300): **routes, 749.9 km, 386 min** |
| truck-lowbridge-007 PA | destination: PA 38, Oneida Valley Road; the snap falls on a service road (2 ways) behind it | `maxweight=10` (way 161203006) | 10.0 t | destination moved to (40.8612, -79.8953): routes, 19.8 km |
| truck-lowbridge-040 KY | destination: KY 30 / KY 315 | `maxweight=62000 lbs`, `44000 lbs` | 28.1 t, 19.9 t | same trip, same ends, truck of 28,000 kg (just under 62,000 lb): routes, 51.0 km |
| truck-lowbridge-068 WI | destination: Elmwood Avenue, an area of 20 ways ringed by CTH VV, Main Street, Waukesha Avenue | `maxweight=6 st` | 5.44 t | destination moved to (43.0480, -88.1700): routes, 24.2 km |

**Parsing is right.** `5 st` is stored as 453 units of 10 kg, `62000 lbs` as 2812, `44000 lbs` as 1995 (now in `tests/test_tags.py`). The harness picks truck ends by road class only and does not look at the limits of the end's own road, so such ends are expected in the set.

**Why small truck limits on motorways are not treated as suspect.** Limits under 10 t in the US extracts (`data/nav7/pool`):

| Class | `maxweight` ways | `maxweight:hgv` ways |
|---|---|---|
| motorway | 1,015 | 459 |
| motorway_link | 725 | 224 |
| trunk | 97 | 271 |
| trunk_link | 18 | 13 |

They are not scattered typos. Whole roads carry one value. The ways named: New Jersey `5 st` is 902 motorway ways, about 900 of them the Garden State Parkway; California `4.5 st` is 314, mostly I-580 (MacArthur Freeway) and CA 85; California `6000 lbs` is 110, mostly the Arroyo Seco Parkway. Not looked up by name: Virginia `8 st` 146 trunk ways, North Carolina `20000 lbs` 96, Indiana `19500 lbs` 74, New Mexico `5 st` 25. That is the pattern of a mapped truck ban on a whole road. A rule that ignores "implausible" limits on motorways would open all of them to a 36 t truck, so none was added.

What was checked outside OSM: Kentucky's 62,000 lb is a real road class (603 KAR 5:066, class AA; the 44,000 lb class was seen only on a KYTC map). **Not confirmed:** a public source for the 5-ton limit on Paseo del Norte. If that tag is wrong, the fix is in OSM.

**Changed in the engine:** `no_legal_route` for a vehicle now names the end and the limit, and `error.blocking` lists that road first, with a `location`. Before, `blocking` held the first five limits of the car route, which for 007 and 040 did not include the road that closes the destination in. `lowbridge-cells batch` prints `blocking` too.

| Trip | Message after "every route breaks this vehicle's limits; " |
|---|---|
| 008 | the origin can only be left over Paseo del Norte Boulevard Northwest: 4.5 t weight limit, vehicle 36.3 t |
| 007 | the destination can only be reached over Oneida Valley Road: 10.0 t weight limit, vehicle 36.3 t |
| 040 | the destination can only be reached over Booneville Road: 28.1 t weight limit, vehicle 36.3 t |
| 068 | the destination can only be reached over County Highway VV: 5.4 t weight limit, vehicle 36.3 t |

## #341: state-177, New Jersey

**Cause.** The origin is on Aaron Burr Court, an ordinary street in an area of 4 ways whose only way out is Concordia Circle, `access=destination` (way 11661342). The engine opened destination-only roads only when the end's *own* road was destination-only. This limit was written down in `VehicleAccess.swift`.

**Fix.** When no route exists under the old rule, the engine looks at the area around each end. If it can only be left (or entered) over destination-only roads, those open for this trip, and the route carries a `destination_only` warning naming the road.

- It runs only after the search has failed, so on a whole graph a trip that routes today does not reach the new code.
- On a graph joined from cells, an area that reaches a road leaving the loaded cells, or a node known from highway-level cells only, never counts as closed in. The corridor loop then loads more, as before. Without this, a half-loaded street grid would look closed in. One case is not seen: a one-way road that enters the destination's area from a cell that is not loaded.
- A road closed for another reason (vehicle limit, time rule) never opens.
- "Closed in" means at most 80 km of road, each direction counted (40 km of two-way street). A destination-only link between two large parts of the network stays closed.

| | Before | After |
|---|---|---|
| state-177 | `no_legal_route` | **15.7 km, 16.6 min**, warning on Concordia Circle |

**The size limit comes from data.** Areas of ordinary road with destination-only ways at their edge, not connected to the main network otherwise (undirected, way length in km):

| State | Areas | with a street, not only service roads | p99 (all) | Largest |
|---|---|---|---|---|
| New Jersey | 778 | 41 | 2.0 | 27.7 |
| Wisconsin | 491 | 6 | 1.4 | 122.8, then 6.0 |
| Colorado | 1,723 | 99 | 3.0 | 34.5, 34.5, 18.7 |

The limit holds all of them but the 122.8 km one, which was not looked into (it may be an island). So #341 was not one odd trip: by this count, ends in such areas exist in each of the three states.

## Nothing else changed

| Set | Result |
|---|---|
| 28 truck trips of NAV-7, US cells | 22 that routed: **22 with the same edges and time**. 4 refused: still refused, new message. 2 that had timed out: `truck-highway-006` routes (645.9 km), `truck-lowbridge-014` is refused; both answer the same (route or refusal) on unmodified main |
| the new rule (the "can only be left / reached over" warning) in those 28 | never used |
| NC trips500 gate, whole graph and cells | 500 of 500 `same` before and after; class, time, distance, cells and rounds compared per trip: **0 differing values** |
| after the last rebase (NAV-2 and others on main) | the 28 truck trips and state-177 again: same result; every 5th NC trip (100): 0 differing values |

`truck-lowbridge-014` (New Jersey to New York) is a fifth refusal of the #340 kind, hidden by the NAV-7 timeout: "the origin can only be left over East Peripheral Road: 13 ft 0 in clearance, vehicle 13 ft 6 in".

Tests: `swift test` in the engine package, 204 passed (6 new or rewritten cases in `VehicleAccessTests`); all Python tests, 212 passed and 2 skipped. Both after the last rebase. The full 500-trip gate ran on the commit before that rebase. `testDestinationOnlyNoThroughRoute` asserted the behaviour of #341 on a 1 km dead end; it now has large areas on both sides, where the refusal still holds.

## What a rebuild of the cells would change

Nothing. `engine/build` is untouched.

## Not done

- **A truck whose end is closed in still gets no route.** The engine does not move the end to the nearest legal road or offer a last stretch over a limited one; that is a product decision (posted limits often exempt local deliveries, which these tags do not say).
- `maxweight=10` without a unit is read as 10 metric tonnes, as OSM defines it. On a US sign it probably means 10 short tons (9.07 t), so the stored limit is up to 10% too high. This is a builder change with a cell rebuild, and is outside this story.
- `Detours.swift` keeps the route's own opened roads open, but does not open roads for a stop that is itself closed in; that stop gets no detour time, as before.
