# Parking: research and what was built

Researched and built 28-29 December 2026. Format and rules of the feature: `docs/interfaces/parking.md`.

## The problem

The app named parking only after arrival: up to three lots by straight-line distance, with no word on garage, fee or who may park,
and nothing about the street. Drivers need it before they get there, and they need to know where kerb parking may be.

## What data exists

Measured on the 21 December 2026 OpenStreetMap planet and the app's own US walking tiles.

| Source | What it gives | US coverage | Verdict |
|---|---|---|---|
| OpenStreetMap `parking:left/right/both` | parking or no parking per side, fee, time limit, permit | 0.17% of residential street miles, 0.5% of tertiary, 1% of primary | Used where present. Far too thin to rely on |
| OpenStreetMap street class (already in the walking tiles) | home street, through street, main road, bridge, tunnel, stop signs, signals, crossings | every US street | The basis of "likely" and "maybe" |
| OpenStreetMap `amenity=parking` | lots and garages, often with kind, fee and access | wide | Already in search; details added by a bundled table |
| City open data (New York sign locations, San Francisco regulations, Washington DC blockfaces, Seattle) | real rules per kerb | a handful of cities, each in its own format | Not used: region-specific. Licences need checking one by one before any use |
| Commercial curb and availability services | live or surveyed curb data | city by city | Not used: paid |

Google Maps' published parking features are about lots, garages and a "parking difficulty" mark
([2017 announcement](https://blog.google/products-and-platforms/products/maps/put-it-park-new-features-google-maps/));
it describes no street-by-street suggestions. No claim is made here about what it does today beyond that.

## What "likely" rests on, and what it does not

It is a rule of thumb, not a measurement: US home streets usually allow kerb parking, through streets in town are often metered or
signed, main roads are not worth sending anyone to. Parking is kept clear of corners, crossings, signals and stop signs using the
usual distances (for example [Pennsylvania's driver's manual](https://www.pa.gov/agencies/dmv/driver-services/pennsylvania-drivers-manual/online-drivers-manual/everyday-driving-skills/parking):
20 ft from a crosswalk at a corner, 30 ft from a stop sign or signal). Homeowner-association bans, unmarked permit zones, hydrants and
driveways are invisible to it. Hence every list says to check the signs, and nothing says a space is free or legal.

## Later

- Learn from the driver: remember where they actually parked and mark that street for them next time (on the phone only).
- "Circle the block": one button that loops the likely streets when the first one is full.
- A spoken line as the drive ends, so the list does not need a glance.
- City curb data for the few cities worth it, if the drive tests show the guesses fail downtown.
