# NAV-3: arrival times and route quality across the US

@@SUMMARY@@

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
- **Calls:** 1,236 of the 1,500 budget (434 tuning, 545 held out, 227 North Carolina, 28 regression trips, 2 for the compare page). Answers stayed in the memory of
  `scripts/nav3/yardstick.py`; only aggregates over 8 or more trips were written.
- **"Before"** on the held-out sets is LB-197's constants routed inside the cells the new model loaded.
- The Mac was heavily loaded throughout (load average 100 to 1,000), so nothing here is a timing result.

## Held out: 324 US trips

@@HELD@@

## Held out: North Carolina, 225 trips

@@NC@@

## Tuning trips

"After" here is the new constants on the old model's routes; 106 of these trips were also routed again, and their share on TomTom's roads went from 47% to 50% at midday.

@@TUNE@@

## Route quality

@@QUALITY@@

## Cells

@@CELLS@@

## Regression suite (#198)

Re-recorded on purpose. 45 of the 50 trips are routed (5 have no legal route); their times rise, and 22 take other roads. On the 28 car trips against TomTom's typical time:
median ratio 0.80 before, 1.01 after; median error 19.7% before, 7.9% after; trips on TomTom's roads 57% both times.

@@REG@@

## Compare page (#194)

Run once with `--tomtom` on a Durham trip (2 calls): all five routes came back with a time and a line, and the "more than 15% off" flag was computed. No screenshot: it would store and
publish TomTom's route.

## Not done, and known limits

@@LIMITS@@

## Reproduce

```
python3 ml/typical/fetch_sources.py && uv run python scripts/nav3/network_stats.py --out data/nav3/network.json && python3 ml/typical/typical_speeds.py
uv run python scripts/nav3/yardstick.py serve us_heldout --max-calls 600 &      # needs the key; keeps the answers in memory
scripts/nav3/route_pair.sh us_heldout
uv run python scripts/nav3/yardstick.py ask us_heldout after data/nav3/us_heldout.after.jsonl     # and before
python3 scripts/nav3/tables.py data/nav3/yard/us_heldout/before.json data/nav3/yard/us_heldout/after.json
```
