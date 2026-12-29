# Stops at the next exits

On a freeway, the "Along your route" sheet (the fuel button) opens on **Exits**: each exit in the next 30 miles with its number, what
the sign says, the driving time to it, and one gas, food and rest area stop. Tapping a stop adds it to the trip. Before a drive, the
same chip is there whenever the route has freeway exits ahead; the sheet then still opens on Gas.

Nothing is added to the driving screen.

## How a stop gets its exit

1. `Engine.highwayExits` walks the route's `edge_ids`: every ramp leaving a motorway the route is on, and every numbered ramp
   leaving a trunk road. Number and sign text come from the ramp edge in the road graph.
2. The search index is asked for gas, food and rest places within 1.5 km of each ramp; the 4 nearest of each kind per exit are kept.
3. One `Engine.detours` search says where the route would be left to reach each place. A place is listed at the exit only if that is
   its gore (within 150 m), so a station that looks close but is reached from another exit is not listed here. At most 8 minutes added.
4. A **rest area** counts only off a ramp with no exit number, or one whose sign says rest area, service area or plaza, travel plaza
   or welcome center. A signed one with no place in the data is offered as its ramp.

Exits with nothing are left out. Exits less than 800 m ahead are not offered, and one the car comes within 300 m of leaves the list.
The list is looked up again every 5 miles and after a reroute.

## Limits

- It is only as good as OpenStreetMap: a missing station, exit number or sign is missing here.
- Opening hours are not checked, so nothing says a place is open.
- The time to an exit is the route's own step times, scaled by how the arrival time is running (traffic, pace).
- Rest areas mapped only as `highway=rest_area` are not in the search index; they appear when they have toilets or a picnic site
  mapped, or a signed ramp.
- Truck-stop exits, lodging and charging are not in this view (charging and lodging keep their own chips).
