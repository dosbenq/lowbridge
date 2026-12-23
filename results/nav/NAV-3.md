# NAV-3: arrival times and route quality across the US

**Our times were about 12% short of TomTom's typical times, and 31% short on short metro trips. On 324 held-out US trips the median error is now 6.8%, from 13.9%; the median ratio is 1.01, from 0.88.**

- The done-when bar (median error within 10%) is met overall, for metro and highway trips, at midday. It is just missed in the morning peak (10.1%), and **not** met on trips under 5 km (15.4%),
  in New York (16.3%), or in the evening peak (13.0%).
- **Long trips got worse.** US highway trips: 3.3% to 5.1%, now 5% slow instead of 2%. North Carolina cross-state trips: 4.6% to 10.0%, now 10% slow instead of 4%. Over all 225 held-out
  North Carolina trips the median error went from 6.8% to 7.8%, although city trips there halved (18.3% to 9.3%).
- Trips on TomTom's roads: up on the US set (58% to 63%), down on the North Carolina set (68% to 64%).

## Work in progress: paused 2026-12-23, do not merge yet

The tables below are from before these two changes, which are committed but not fully checked:

1. **Minor-road preference** (route choice only, reported times untouched): 15 s per km for cars, 45 s for trucks. Checked with the old freeway table: 69 to 44 changed trips scored worse,
   all five rejected sample routes repaired, no illegal route. The car value comes from the tuning half by criteria set beforehand; the truck value is a judgement (the criteria gave 0).
2. **Midday freeway speed in town** 63 mph instead of 60 (`SUBURBAN = 0.7` in `ml/typical/typical_speeds.py`; the rush-hour speeds stay at FHWA's). Median error on 100 check trips: North Carolina
   cross-state 10.1% to 7.5%, US highway 5.1% to 4.1%. Those trips had been seen before in aggregate, so they are a check, not a clean held-out set.

TomTom calls: 1,486 of 1,500. No more are planned.

Next steps, one heavy job at a time, on the merged tree (`main` is in up to #358):
- [ ] Build the engine (release), run the engine tests
- [ ] Re-record the regression suite with it, check the changed trips against Valhalla, run the detectors
- [ ] Cells gate on 80 NC trips (16 trucks, 50 cars whose road the preference changed, 14 others)
- [ ] Judge the 20-trip sample and all 500 NC trips again under the new freeway table
- [ ] Guidance, TripPlanner, AlongRoute and Python tests; app build in the shared derived-data folder
- [ ] Replace this section and the tables, update the PR body and the review comment (add: read TomTom's and the cities' terms before a public release), check the macOS CI job

## What changed

- **Typical speeds.** The engine used speed limits, with a small surcharge on minor town streets. It now multiplies the speed-limit time by a factor for the road class, for
  town or country, and for the hour of a weekday or weekend ([costs.md](../../docs/interfaces/costs.md)). A signal costs 12 s instead of 2 s.
- **The numbers ship in the app and need no key.** They are computed by `ml/typical/typical_speeds.py` from public measurements ([sources and terms](../../ml/typical/README.md)):
  FHWA's 2025 national median speeds for the level, and open data of Austin, Chicago and New York for the shape of the day.
- **The app sends the departure time**, so a route asked for at 17:00 is priced at evening speeds. A request without a time is priced at midday.
- **Live traffic** (the existing bring-your-own-key path) starts from free flow, not from the new typical time, so the usual slowdown is not counted twice.
- **No format change.** Everything is computed from fields the graph and the published cells already have. No cell was rebuilt.

| Road | Time factor, country | Time factor, town, midday |
|---|---|---|
| motorway | 0.97 | 1.08 |
| trunk | 0.96 | 1.06 |
| primary | 0.90 | 1.21 |
| secondary, tertiary, unclassified | 1.03 | 1.38 |
| residential, living street, service | 1 | 1.25 |

Town: 15 or more junctions per km2 (was 25). Against midday, both streets and freeways in town take about 1.2 times as long between 16:00 and 18:00.

## How it was measured

- **Reference:** TomTom Routing, typical (historic) traffic for the departure time. Wednesday 13 January 2027: every trip at 11:00 local, and a subset of metro trips also at 7:30 and 16:30.
- **Trips** (`scripts/nav3/make_trips.py`, seeded): 324 to look at while choosing (10 metros, 12 rural areas), 324 held out (10 **other** metros, 12 other rural areas), and the
  225 North Carolina car trips LB-197 held out. Both sides choose their own route; "same roads" is the share of trips with 80% of our route within 15 m of TomTom's.
- **TomTom's part.** No shipped number is computed from a TomTom answer. Its aggregates over the tuning trips did inform two choices, made before any held-out result was seen: the signal
  delay (2, 5, 8, 12 and 15 s were compared; 12 s is inside the Highway Capacity Manual's 10 to 20 s for level of service B, 15 s scored slightly better) and splitting New York's
  freeways into dense and suburban halves after urban freeways came out 7 to 8% slow. Whether that much use fits their terms (LB-196, clause 11.4) is the owner's call.
- **Calls:** 1,286 of the 1,500 budget (434 tuning, 545 held out, 227 North Carolina cars, 50 trucks, 28 regression trips, 2 for the compare page). Answers stayed in the memory of
  `scripts/nav3/yardstick.py`; only aggregates over 8 or more trips were written.
- **"Before"** on the held-out sets is LB-197's constants routed inside the cells the new model loaded.
- The Mac was heavily loaded throughout (load average 100 to 1,000), so nothing here is a timing result.

## Held out: 324 US trips

Ratio is our time over TomTom's typical time: median (p10 to p90). Error is the distance of that ratio from 1. Every group is midday except the last two rows. Two numbers under n: after / before
(our own route length or main road changed the group).

| Group | n | ratio before | ratio after | median error before | after | within 10% before | after | within 20% after | same roads before | after |
|---|---|---|---|---|---|---|---|---|---|---|
| all | 324 | 0.88 (0.61 to 1.03) | 1.01 (0.82 to 1.11) | 13.9% | 6.8% | 41% | 67% | 90% | 58% | 63% |
| stratum / highway | 44 | 1.02 (0.96 to 1.07) | 1.05 (0.99 to 1.12) | 3.3% | 5.1% | 96% | 84% | 100% | 66% | 70% |
| stratum / metro_long | 60 | 0.92 (0.81 to 1.02) | 1.03 (0.94 to 1.11) | 8.7% | 6.1% | 68% | 78% | 97% | 63% | 72% |
| stratum / metro_medium | 80 | 0.82 (0.66 to 0.96) | 0.99 (0.84 to 1.09) | 18.1% | 6.6% | 24% | 69% | 95% | 52% | 62% |
| stratum / metro_short | 80 | 0.69 (0.48 to 0.91) | 0.94 (0.71 to 1.11) | 31.1% | 12.8% | 8% | 42% | 72% | 48% | 52% |
| stratum / rural | 36 | 0.98 (0.87 to 1.12) | 1.02 (0.89 to 1.10) | 4.7% | 5.2% | 67% | 75% | 92% | 67% | 78% |
| stratum / town_short | 24 | 0.80 (0.71 to 0.89) | 1.00 (0.86 to 1.10) | 19.7% | 6.9% | 4% | 75% | 96% | 67% | 46% |
| length / 0-5 km | 34 / 38 | 0.69 (0.45 to 0.85) | 0.87 (0.68 to 1.07) | 31.5% | 15.4% | 3% | 44% | 71% | 47% | 59% |
| length / 15-40 km | 86 / 83 | 0.88 (0.69 to 0.99) | 0.99 (0.83 to 1.10) | 12.7% | 6.9% | 37% | 65% | 94% | 55% | 63% |
| length / 40-120 km | 79 / 76 | 0.94 (0.82 to 1.03) | 1.03 (0.94 to 1.13) | 7.2% | 5.7% | 68% | 81% | 94% | 63% | 75% |
| length / 5-15 km | 80 / 82 | 0.79 (0.57 to 0.90) | 0.97 (0.81 to 1.13) | 21.6% | 7.9% | 8% | 57% | 85% | 55% | 50% |
| length / over 120 km | 45 | 1.02 (0.94 to 1.07) | 1.05 (0.98 to 1.11) | 3.3% | 5.2% | 93% | 82% | 100% | 67% | 71% |
| mostly / freeway rural | 8 | 1.02 (0.99 to 1.04) | 1.05 (1.01 to 1.07) | 2.4% | 4.9% | 100% | 100% | 100% | 100% | 88% |
| mostly / freeway urban | 98 / 84 | 0.90 (0.72 to 1.01) | 1.00 (0.86 to 1.11) | 9.6% | 7.0% | 52% | 67% | 97% | 73% | 76% |
| same roads, freeway urban | 63 / 52 | 0.91 (0.73 to 1.02) | 1.02 (0.89 to 1.10) | 9.4% | 6.3% | 54% | 70% | 100% | 100% | 100% |
| mostly / mixed | 147 / 148 | 0.90 (0.66 to 1.03) | 1.02 (0.84 to 1.11) | 11.4% | 6.2% | 46% | 71% | 90% | 51% | 56% |
| same roads, mixed | 60 / 55 | 0.95 (0.74 to 1.03) | 1.04 (0.92 to 1.10) | 6.7% | 6.1% | 62% | 82% | 100% | 100% | 100% |
| mostly / primary urban | 18 / 24 | 0.70 (0.55 to 0.81) | 0.95 (0.77 to 1.09) | 30.0% | 9.9% | 0% | 50% | 83% | 54% | 56% |
| mostly / secondary urban | 18 / 33 | 0.69 (0.47 to 0.83) | 1.00 (0.80 to 1.18) | 31.5% | 8.2% | 3% | 56% | 78% | 39% | 67% |
| same roads, secondary urban | 9 / 11 | 0.74 (0.58 to 0.87) | 1.02 (0.92 to 1.23) | 26.1% | 6.9% | 9% | 56% | 78% | 100% | 100% |
| place / Durham-Raleigh | 24 | 0.97 (0.81 to 1.09) | 1.07 (0.99 to 1.20) | 8.0% | 6.9% | 62% | 62% | 88% | 58% | 71% |
| place / Houston | 24 | 0.83 (0.60 to 1.02) | 1.01 (0.86 to 1.10) | 17.0% | 6.1% | 33% | 71% | 96% | 38% | 67% |
| place / Miami | 24 | 0.75 (0.58 to 0.94) | 0.93 (0.82 to 1.02) | 24.7% | 8.5% | 17% | 62% | 92% | 42% | 33% |
| place / Minneapolis | 24 | 0.91 (0.81 to 1.04) | 1.07 (0.99 to 1.16) | 8.7% | 7.6% | 62% | 62% | 96% | 71% | 79% |
| place / Nashville | 24 | 0.91 (0.70 to 1.02) | 1.01 (0.91 to 1.09) | 11.3% | 5.1% | 50% | 79% | 96% | 58% | 79% |
| place / New York | 24 | 0.67 (0.42 to 0.97) | 0.84 (0.67 to 1.04) | 33.4% | 16.3% | 21% | 38% | 62% | 33% | 50% |
| place / Philadelphia | 24 | 0.73 (0.51 to 0.92) | 0.93 (0.75 to 1.09) | 26.9% | 8.9% | 21% | 54% | 83% | 50% | 38% |
| place / Phoenix | 24 | 0.85 (0.61 to 1.01) | 1.03 (0.94 to 1.15) | 14.8% | 6.1% | 33% | 71% | 88% | 54% | 58% |
| place / San Francisco | 24 | 0.76 (0.57 to 0.92) | 0.93 (0.74 to 1.01) | 23.7% | 7.0% | 21% | 54% | 83% | 62% | 71% |
| place / St. Louis | 24 | 0.86 (0.67 to 1.00) | 0.99 (0.86 to 1.09) | 14.1% | 6.0% | 33% | 79% | 100% | 67% | 75% |
| peak trips / midday | 110 | 0.82 (0.58 to 0.98) | 0.99 (0.83 to 1.10) | 18.3% | 7.1% | 36% | 64% | 90% | 58% | 66% |
| peak trips / am | 110 | 0.77 (0.55 to 0.96) | 0.98 (0.77 to 1.16) | 23.3% | 10.1% | 23% | 49% | 84% | 58% | 57% |
| peak trips / pm | 110 | 0.69 (0.47 to 0.93) | 0.99 (0.72 to 1.18) | 30.7% | 13.0% | 11% | 40% | 69% | 46% | 47% |

## Held out: North Carolina, 225 trips

The old constants were tuned on this state, so there was less to gain, and **overall it got slightly worse** (6.8% to 7.8%). City and suburban trips improve; long trips lose. Cross-state trips were 4% slow and
are now 10% slow. The groups point at freeways in built-up areas (1.03 to 1.10 on the same roads): North Carolina's suburban freeways run closer to their limit at midday than the national factor of 1.08
says. The model was not adjusted after seeing this, because these trips are the held-out set.

| Group | n | ratio before | ratio after | median error before | after | within 10% before | after | within 20% after | same roads before | after |
|---|---|---|---|---|---|---|---|---|---|---|
| all | 225 | 0.97 (0.79 to 1.08) | 1.05 (0.92 to 1.14) | 6.8% | 7.8% | 65% | 63% | 93% | 68% | 64% |
| stratum / nc_city | 56 | 0.83 (0.71 to 1.10) | 0.98 (0.81 to 1.22) | 18.3% | 9.3% | 23% | 54% | 77% | 80% | 77% |
| stratum / nc_cross_state | 56 | 1.04 (0.98 to 1.08) | 1.10 (1.03 to 1.13) | 4.6% | 10.0% | 98% | 52% | 100% | 66% | 59% |
| stratum / nc_highway | 56 | 1.00 (0.91 to 1.07) | 1.05 (0.98 to 1.13) | 4.7% | 6.3% | 88% | 75% | 100% | 62% | 59% |
| stratum / nc_suburban | 57 | 0.92 (0.82 to 1.06) | 1.04 (0.93 to 1.14) | 9.7% | 6.2% | 53% | 70% | 95% | 61% | 61% |
| length / 0-5 km | 25 / 26 | 0.83 (0.71 to 1.16) | 1.01 (0.89 to 1.22) | 18.2% | 8.5% | 23% | 56% | 76% | 88% | 96% |
| length / 15-40 km | 50 / 49 | 0.94 (0.85 to 1.06) | 1.05 (0.94 to 1.14) | 8.2% | 5.8% | 59% | 74% | 96% | 61% | 60% |
| length / 40-120 km | 43 / 44 | 0.99 (0.90 to 1.07) | 1.05 (0.98 to 1.13) | 4.4% | 6.4% | 89% | 72% | 100% | 61% | 63% |
| length / 5-15 km | 42 | 0.83 (0.71 to 1.08) | 0.99 (0.80 to 1.16) | 17.6% | 9.3% | 24% | 52% | 81% | 71% | 62% |
| length / over 120 km | 65 / 64 | 1.04 (0.96 to 1.08) | 1.09 (1.02 to 1.13) | 4.6% | 9.2% | 98% | 57% | 100% | 66% | 57% |
| mostly / freeway urban | 41 / 37 | 1.03 (0.90 to 1.07) | 1.10 (1.03 to 1.14) | 4.9% | 10.5% | 89% | 46% | 100% | 78% | 76% |
| same roads, freeway urban | 27 / 22 | 1.03 (0.95 to 1.06) | 1.10 (1.05 to 1.13) | 4.2% | 10.5% | 96% | 48% | 100% | 100% | 100% |
| mostly / mixed | 132 / 131 | 0.97 (0.82 to 1.07) | 1.05 (0.93 to 1.13) | 5.6% | 6.7% | 73% | 71% | 97% | 64% | 58% |
| same roads, mixed | 63 / 66 | 0.97 (0.82 to 1.07) | 1.05 (0.92 to 1.12) | 6.3% | 7.7% | 65% | 70% | 97% | 100% | 100% |
| mostly / secondary rural | 8 / 9 | 0.93 (0.81 to 1.10) | 0.99 (0.82 to 1.17) | 11.0% | 8.6% | 44% | 62% | 75% | 67% | 62% |
| mostly / tertiary urban | 9 | 0.83 (0.72 to 1.14) | 1.01 (0.91 to 1.22) | 21.9% | 8.1% | 11% | 56% | 78% | 100% | 100% |
| same roads, tertiary urban | 9 / 8 | 0.81 (0.71 to 1.15) | 1.01 (0.91 to 1.22) | 22.4% | 8.1% | 12% | 56% | 78% | 100% | 100% |

## Tuning trips

"After" here is the new constants on the old model's routes; 106 of these trips were also routed again, and their share on TomTom's roads went from 47% to 50% at midday.

| Group | n | ratio before | ratio after | median error before | after | within 10% before | after | within 20% after | same roads before | after |
|---|---|---|---|---|---|---|---|---|---|---|
| all | 324 | 0.87 (0.63 to 1.05) | 1.04 (0.87 to 1.16) | 14.3% | 7.2% | 38% | 64% | 88% | 55% | 55% |
| stratum / highway | 44 | 1.02 (0.96 to 1.06) | 1.05 (0.99 to 1.11) | 3.3% | 5.7% | 96% | 84% | 100% | 68% | 68% |
| stratum / metro_long | 60 | 0.92 (0.83 to 1.02) | 1.05 (0.96 to 1.16) | 9.4% | 6.2% | 53% | 72% | 88% | 62% | 62% |
| stratum / metro_medium | 80 | 0.82 (0.68 to 0.97) | 1.03 (0.90 to 1.17) | 18.8% | 7.9% | 20% | 62% | 90% | 54% | 54% |
| stratum / metro_short | 80 | 0.74 (0.50 to 0.86) | 0.99 (0.78 to 1.14) | 26.8% | 9.3% | 5% | 54% | 82% | 48% | 48% |
| stratum / rural | 36 | 1.00 (0.88 to 1.15) | 1.06 (0.94 to 1.20) | 6.0% | 7.2% | 64% | 64% | 83% | 58% | 58% |
| stratum / town_short | 24 | 0.80 (0.65 to 0.93) | 1.04 (0.90 to 1.18) | 20.4% | 9.5% | 21% | 54% | 88% | 42% | 42% |
| length / 0-5 km | 35 | 0.62 (0.47 to 0.86) | 0.95 (0.67 to 1.19) | 38.0% | 12.8% | 0% | 46% | 71% | 37% | 37% |
| length / 15-40 km | 80 | 0.85 (0.73 to 1.00) | 1.03 (0.92 to 1.16) | 15.5% | 6.1% | 29% | 72% | 95% | 54% | 54% |
| length / 40-120 km | 79 | 0.95 (0.83 to 1.09) | 1.05 (0.96 to 1.17) | 8.5% | 6.2% | 60% | 68% | 86% | 60% | 60% |
| length / 5-15 km | 85 | 0.78 (0.60 to 0.91) | 1.03 (0.84 to 1.16) | 22.2% | 9.3% | 13% | 53% | 87% | 55% | 55% |
| length / over 120 km | 45 | 1.02 (0.97 to 1.07) | 1.06 (1.00 to 1.12) | 3.5% | 6.1% | 91% | 80% | 96% | 64% | 64% |
| mostly / freeway urban | 85 | 0.90 (0.72 to 1.01) | 1.04 (0.89 to 1.12) | 10.2% | 7.1% | 49% | 68% | 93% | 76% | 76% |
| same roads, freeway urban | 52 | 0.93 (0.73 to 1.01) | 1.04 (0.87 to 1.11) | 7.8% | 6.2% | 60% | 69% | 98% | 100% | 100% |
| mostly / local rural | 8 | 0.90 (0.56 to 1.15) | 0.99 (0.58 to 1.18) | 20.7% | 19.5% | 25% | 25% | 50% | 25% | 25% |
| mostly / mixed | 135 | 0.89 (0.73 to 1.05) | 1.04 (0.94 to 1.16) | 12.2% | 5.8% | 42% | 74% | 92% | 54% | 54% |
| same roads, mixed | 58 | 0.91 (0.79 to 1.05) | 1.03 (0.94 to 1.13) | 9.6% | 5.0% | 52% | 84% | 95% | 100% | 100% |
| mostly / primary urban | 25 | 0.73 (0.51 to 0.84) | 0.99 (0.79 to 1.13) | 27.4% | 7.0% | 0% | 60% | 88% | 44% | 44% |
| same roads, primary urban | 10 | 0.74 (0.63 to 0.81) | 1.01 (0.90 to 1.08) | 26.0% | 4.8% | 0% | 80% | 100% | 100% | 100% |
| mostly / secondary urban | 32 | 0.74 (0.50 to 0.83) | 1.10 (0.84 to 1.21) | 26.4% | 13.5% | 6% | 34% | 78% | 28% | 28% |
| peak trips / midday | 55 | 0.84 (0.58 to 0.97) | 1.03 (0.87 to 1.13) | 17.9% | 7.6% | 27% | 66% | 91% | 51% | 51% |
| peak trips / am | 55 | 0.79 (0.55 to 0.95) | 1.00 (0.81 to 1.15) | 21.3% | 9.6% | 18% | 51% | 86% | 49% | 49% |
| peak trips / pm | 55 | 0.71 (0.45 to 0.86) | 1.01 (0.68 to 1.18) | 31.6% | 13.0% | 4% | 42% | 69% | 31% | 31% |

## Route quality

Weird-route detectors (LB-193) and overlap on the 500 NC trips (`scripts/nav3/nc_quality.py`):

| | before | after |
|---|---|---|
| Trips with a detector hit | 36 | 36 |
| motorway_hop / u_turn / service_edges / detour_ratio / banned | 17 / 8 / 9 / 2 / 0 | 17 / 7 / 10 / 2 / 0 |
| Car trips with 80% of their road on Valhalla's or OSRM's route | 92% | 85% |
| Truck trips, the same | 90% | 70% |
| Car time over Valhalla's, median | 1.00 | 1.07 |

- The total is unchanged but the trips are not the same: 7 lost a hit and 7 gained one (gained: c172, c296, c368, c378, c385, c422, t499).
- **Agreement with Valhalla and OSRM fell.** LB-197's constants were tuned to those two, and neither knows typical traffic. Against TomTom, which does, agreement rose on the US held-out trips (58% to 63%) and fell on the North Carolina ones (68% to 64%).
- **Trucks** (the 50 LB-192 tractor-trailer trips against TomTom's truck routing, midday): median error 10.1% before, 6.7% after; median ratio 0.90, then 0.95. Routes on TomTom's roads: 36%
  before, 32% after (2 trips fewer), low both times. The times are better; the truck routes are not, and why they differ this much from TomTom's was not looked into.
- In CI, three new hits on two of the 50 regression trips are allowlisted with their reason: both trips start or end at Northgate, a point that snaps onto the I-85 carriageway, so the route must
  turn round at an interchange (the allowlist already had this cause). One of them, Brightleaf to Northgate, grew from 7.0 to 12.2 km. Please look at these in review.

## Cells

`lowbridge-cells gate` on the NC cells (`data/ww6`) against the whole NC graph, with the app's rule `auto,end4,pop30`: **424 of 424 trips identical** (same edges, time, distance, geometry, maneuvers and
warnings). That is 408 car trips (all city, suburban and highway trips and 70 of 112 cross-state) and 16 of the 50 truck trips; the other 76 were not run, to free the shared Mac.

## Regression suite (#198)

Re-recorded on purpose. 45 of the 50 trips are routed (5 have no legal route); their times rise, and 22 take other roads. On the 28 car trips against TomTom's typical time:
median ratio 0.80 before, 1.01 after; median error 19.7% before, 7.9% after; trips on TomTom's roads 57% both times.

| Trip | s before | s after | Valhalla s | km before | km after | same road as Valhalla before | after |
|---|---|---|---|---|---|---|---|
| car guess_rd to fayetteville | 774 | 1015 | 708 | 11.1 | 11.1 | 100% | 100% |
| car southpoint_n to alston | 279 | 337 | 239 | 3.1 | 3.1 | 100% | 100% |
| car station to nccu | 337 | 445 | 376 | 3.2 | 4.6 | 94% | 7% |
| car i85_n to brightleaf | 524 | 777 | 541 | 7.0 | 7.0 | 94% | 94% |
| car lakewood to roxboro | 681 | 1021 | 864 | 9.2 | 15.4 | 37% | 79% |
| car nccu to ninth | 493 | 670 | 571 | 5.0 | 5.0 | 22% | 22% |
| car erwin to roxboro | 548 | 718 | 554 | 8.9 | 10.4 | 62% | 100% |
| car hillandale to nccu | 683 | 821 | 635 | 11.3 | 11.3 | 99% | 99% |
| car fayetteville to club | 669 | 767 | 649 | 13.5 | 13.5 | 100% | 100% |
| car brightleaf to duke_hosp | 171 | 202 | 247 | 2.7 | 2.7 | 100% | 100% |
| car station to southpoint_n | 609 | 764 | 563 | 8.2 | 8.9 | 42% | 26% |
| car southpoint_n to roxboro | 909 | 1137 | 768 | 12.5 | 15.9 | 27% | 34% |
| car nccu to brightleaf | 331 | 445 | 479 | 4.2 | 4.2 | 16% | 16% |
| car hope_valley to i85_n | 936 | 1231 | 983 | 13.2 | 18.9 | 39% | 91% |
| car bulls to duke_chapel | 410 | 552 | 375 | 5.6 | 5.6 | 100% | 100% |
| car club to cole_mill | 461 | 500 | 687 | 11.7 | 11.7 | 99% | 99% |
| car cole_mill to fayetteville | 773 | 888 | 961 | 14.8 | 14.8 | 99% | 99% |
| car duke_chapel to brightleaf | 356 | 470 | 450 | 4.7 | 4.7 | 38% | 38% |
| car i85_n to lakewood | 771 | 1127 | 867 | 10.3 | 16.0 | 37% | 100% |
| car brightleaf to northgate | 465 | 573 | 441 | 7.0 | 12.2 | 24% | 14% |
| car cole_mill to hope_valley | 531 | 646 | 749 | 10.1 | 9.5 | 99% | 80% |
| car roxboro to cole_mill | 564 | 666 | 805 | 11.9 | 11.9 | 99% | 99% |
| car club to nccu | 492 | 731 | 449 | 6.1 | 6.1 | 100% | 32% |
| car duke_hosp to i85_n | 611 | 825 | 625 | 7.6 | 11.4 | 24% | 100% |
| car roxboro to hillandale | 451 | 552 | 490 | 8.2 | 8.2 | 100% | 100% |
| car hillandale to bulls | 536 | 675 | 501 | 9.1 | 9.1 | 98% | 98% |
| car cole_mill to lakewood | 487 | 573 | 723 | 7.1 | 7.1 | 42% | 42% |
| car duke_hosp to fayetteville | 550 | 657 | 519 | 9.0 | 9.0 | 100% | 100% |
| box truck 13 ft: i85_n to hope_valley | 985 | 1200 |  | 19.0 | 18.4 |  |  |
| tractor-trailer 4.15 m: club to brightleaf | 389 | 568 |  | 5.7 | 5.7 |  |  |
| box truck 13 ft: hope_valley to guess_rd | 827 | 1012 |  | 15.2 | 14.6 |  |  |
| tractor-trailer 4.15 m: cole_mill to alston | 823 | 950 |  | 14.3 | 14.3 |  |  |
| tall truck 4.4 m: roxboro to brightleaf | 582 | 786 |  | 7.9 | 13.1 |  |  |
| tractor-trailer 4.15 m: hillandale to cole_mill | 470 | 585 |  | 5.7 | 8.1 |  |  |
| box truck 13 ft: guess_rd to brightleaf | 440 | 620 |  | 5.3 | 5.3 |  |  |
| tall truck 4.4 m: lakewood to hillandale | 657 | 792 |  | 11.4 | 11.2 |  |  |
| tractor-trailer 4.15 m: bulls to roxboro | 503 | 730 |  | 6.5 | 6.5 |  |  |
| box truck 13 ft: nccu to cole_mill | 758 | 933 |  | 12.0 | 12.0 |  |  |
| tractor-trailer 4.15 m: i85_n to bulls | 623 | 891 |  | 9.0 | 8.8 |  |  |
| tall truck 4.4 m: brightleaf to cole_mill | 466 | 527 |  | 8.1 | 8.1 |  |  |
| tractor-trailer 4.15 m: northgate to roxboro | 440 | 553 |  | 6.5 | 7.6 |  |  |
| box truck 13 ft: cole_mill to guess_rd | 595 | 745 |  | 8.7 | 8.7 |  |  |
| tall truck 4.4 m: duke_chapel to guess_rd | 542 | 732 |  | 6.6 | 7.6 |  |  |
| tractor-trailer 4.15 m: northgate to lakewood | 683 | 818 |  | 12.1 | 12.7 |  |  |
| box truck 13 ft: guess_rd to erwin | 482 | 637 |  | 7.3 | 8.7 |  |  |

## Compare page (#194)

Run once with `--tomtom` on a Durham trip (2 calls): all five routes came back with a time and a line, and the "more than 15% off" flag was computed. No screenshot: it would store and
publish TomTom's route.

## Not done, and known limits

- **Freeways in built-up areas are too slow at midday**, by 2% on the US held-out trips and 10% on the North Carolina ones. This is the most useful next fix, and it needs a public source of midday freeway speeds: FHWA
  publishes only the two peaks, and the shape between them comes from New York.
- **Short trips** are still about 13% too fast (under 5 km). Nothing public measures residential streets, and time to pull out and park is not modelled.
- **Dense old cities** (New York 0.84, Chicago 0.90 in the tuning set) are too fast: one national table cannot tell Manhattan from a suburb. A city factor needs a public source per city.
- **Evening peak**: right in the median (0.99), wide in the spread (p10 0.72, p90 1.18). The day shape is national, not local.
- **Trucks** use the car factors. Suburban truck trips are still 14% too fast (10 trips).
- **Weekends and nights** have factors from the same public sources but were not compared with TomTom.
- **Other countries**: the factors are the US ones whatever `METADATA.country` says. Pass other `IntersectionParams` for a non-US graph.
- **US cells against a whole graph**: only the NC gate was run. WW-20's whole graphs of state pairs are no longer on disk.
- **US-14 (learned speeds as the default, keyed by edge)** is not done here; this is a class, place and hour table. US-13's 1,000-trip set with truck trips is also open.
- **#199's morning run and #201's real drive** were not touched.

## Reproduce

```
python3 ml/typical/fetch_sources.py && uv run python scripts/nav3/network_stats.py --out data/nav3/network.json && python3 ml/typical/typical_speeds.py
uv run python scripts/nav3/yardstick.py serve us_heldout --max-calls 600 &      # needs the key; keeps the answers in memory
scripts/nav3/route_pair.sh us_heldout
uv run python scripts/nav3/yardstick.py ask us_heldout after data/nav3/us_heldout.after.jsonl     # and before
python3 scripts/nav3/tables.py data/nav3/yard/us_heldout/before.json data/nav3/yard/us_heldout/after.json
```
