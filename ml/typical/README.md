# Typical speeds (NAV-3)

The table of typical speeds that ships in the engine (`IntersectionParams` defaults): travel time over speed-limit time by road class, in and
outside towns, and by hour of the day for weekdays and weekends. It is computed from public measurements only. **No number in it is computed from TomTom
data.** TomTom's aggregates on tuning trips informed two choices, the signal delay and the freeway weights; otherwise TomTom is the yardstick in `scripts/nav3/yardstick.py`.

| File | What |
|---|---|
| `fetch_sources.py` -> `sources.json` | server-side aggregates of the public datasets, with the exact queries |
| `../../scripts/nav3/network_stats.py` -> `network.json` | speed-limit time and signals per km by class on our US graph cells |
| `typical_speeds.py` -> `us_typical_speeds.json` | the table; `TypicalSpeedTests` checks that the engine's defaults are equal to it |

## Sources

| Dataset | Used for | Terms |
|---|---|---|
| FHWA, Monthly NHS Traffic Speed (`datahub.transportation.gov`, `ra4w-8xud`), 2025, passenger vehicles | level: national median speed by functional system and area, weekdays 7-8 and 16-17 | listed there as Public Domain U.S. Government |
| City of Austin, Bluetooth Travel Sensors, match summaries (`v7zg-5jg9`), October 2017 | shape of the day on streets | city open data terms of use; the portal lists no licence for this table |
| City of Chicago, Traffic Tracker historical estimates by segment (`4g9f-3jbs`), October 2024 and 2025 | shape of the day on streets (bus GPS) | city data terms of use |
| NYC DOT Traffic Speeds (`i4gi-tjb9`), 5 to 18 October 2026 | shape of the day on freeways: Bronx, Brooklyn and Queens (dense) and Staten Island (suburban), weights 0.3 and 0.7 | NYC open data terms of use; the portal lists no licence for this table |

**Before a public release:** read the three cities' terms, and TomTom's, in full; what ships from them is 24 ratios per road kind, blended and rescaled.

## Known limits

- FHWA covers the National Highway System. Nothing public measures residential streets; they keep LB-197's factor of 1.25.
  Collectors on the NHS are port and airport connectors, so tertiary and unclassified roads take the factor of secondary roads.
- One national table: a New York avenue and a Tampa arterial share a factor (signals and turns are counted on the actual route).
- The freeway shape is the weakest input: one city, and midday freeway speed has no national public measurement. The weights are the mix whose own evening-to-morning ratio equals
  FHWA's national one (63 mph at midday); TomTom's typical times on 100 tuning trips supported that choice over equal weights (60 mph). Portland's I-205 loops (CC BY-SA) and the Pasadena PeMS set (non-commercial) were left out for their licences.
- The shape of the day comes from three large cities, rescaled so that the PM to AM ratio is the national one.
