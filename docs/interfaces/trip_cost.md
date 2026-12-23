# Trip cost model

**Status: PL-7.** Package `app/TripCost`, library `LowbridgeTripCost`, Foundation only, pure functions, no network.
Depends on `app/StayPrices` (PL-11) by local path. It defines its own small input types because the trip model (PL-4)
is not merged yet; adapting to it later means building a `TripCostInput` from it.

> **Every figure is a USD estimate, not a quote.** The result carries `isEstimate: true`, `currency: "USD"` and an
> `assumptions` list. Stay bands are rough bundled figures (see [stay_prices.md](stay_prices.md)).

## API

```swift
import LowbridgeTripCost

let input = TripCostInput(
    days: [TripDay(distanceMetres: 320_000), TripDay(distanceMetres: 180_000)],
    nights: [TripNight(type: .midrangeHotel, season: .peak, place: .coordinate(lat: 35.78, lon: -78.64))],
    vehicle: VehicleFuel(economy: .mpgUS(30), price: .perGallonUS(3.80)),   // or .litresPer100km / .perLitre
    travellers: [Traveller(name: "A", weight: 2), Traveller(name: "B")])    // default: one traveller; equal split
let r = TripCost.estimate(input)
// r.fuelPerDay [DayFuelCost], r.stayPerNight [NightStayCost], r.fuelTotal, r.stayTotal (CostBand),
// r.total (CostBand), r.perTraveller [TravellerShare low/typical/high], r.assumptions, r.isEstimate, r.currency
TripCostResult.displayCents(r.total.typical)   // the only place rounding happens
```

## Rules

- Fuel: `distance x L/100km x price per litre`. mpg (US) and L/100 km convert through one constant, so they agree.
  Invalid economy or price (zero, negative, NaN) counts fuel as 0 and says so in `assumptions`.
- `VehicleFuel.assumedDefault` is 25 mpg and $3.50 per US gallon, flagged as assumptions in the output. Pass the user's
  own values to avoid it.
- Stays: per night, from `StayPrices.estimate` for the region, type and season. A night's place is a region, a
  coordinate (resolved with `StayPrices.region(forLat:lon:)`) or unknown.
- Missing region (unknown place, a coordinate outside the US, or no record): falls back to the mean of the nine
  regional bands for that type and season, and adds `"no region known for a night: ..."` to `assumptions`.
- Fuel is the same in low, typical and high; only stays vary across the band.
- Split: each traveller's share is weight / sum of weights. Weights default to 1 (equal split). Invalid or negative
  weights count as 0; if all are 0 the split is equal. Shares always sum to the total.
- Zero nights: stay cost 0 and an assumption says so. Zero days: fuel 0.
- Not included: tolls, parking, food, tickets, vehicle wear.
- Calculations never round; use `displayCents` when showing a value.

## Tolls (NAV-12)

`TollEstimator.estimate([TollStretch])` and `RouteCostLine.make(distanceMetres:tolls:vehicle:)` turn the engine's `route.tolls` ([route.md](route.md)) into a
low-high USD range plus fuel. Each stretch's state comes from bundled Census outlines (`Resources/us_states.json`, built by `scripts/nav/build_us_states.py`;
a point not inside any outline takes the nearest within about 15 km). The rate comes from `Resources/toll_rates.json`: a named facility first (flat range),
else the state's per-mile range times the stretch length (road) or its flat crossing range (bridge, tunnel), else the stretch is **unpriced** and the text says
so; it is never counted as $0. Low is the cheapest way to pay (transponder, off-peak), high the dearest (plate or mail, peak); 2-axle passenger car only.
Every table entry carries its source URL and year; coverage per state is in `results/nav/NAV-12.md`. `TripCost.estimate` itself still excludes tolls.
