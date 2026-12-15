# Stage 0 (cycle 1, M0 "Measure before building"): summary

Written 2026-12-14. Cycle stopped early on the owner's instruction; LB-002 was finished afterwards (all three regions counted). Each line links to its own results file with sources and rerun commands.

| Story | Status | Key numbers | Builder | Review |
|---|---|---|---|---|
| [LB-001](stage0/LB-001.md) lane tags, Triangle | Done (caveats) | Lanes tagged on 99.6% of motorway km, 99.3% trunk, 73.3% primary, 56.4% secondary. turn:lanes (any) on 24.4% / 13.7% / 11.8% / 11.9%. 1,533 lane-drop junctions (264 tagged turn-only). Of 10 candidates, review judged ~4-5 real traps. | Haiku | Sonnet: pass with caveats |
| [LB-002](stage0/LB-002.md) restriction tags | Done | Share of highway ways, NC / Baden-Württemberg / India southern-zone: maxheight 0.0376% / 0.4906% / 0.0215% (760 / 11,887 / 738 ways); maxweight 0.0119% / 0.5464% / 0.0005%; maxwidth 0.0003% / 0.0316% / 0.0003%; maxlength 0.0002% / 0.0195% / 0.0001%; hgv 1.618% / 0.5115% / 0.0062%; any :conditional 0.0715% / 0.5929% / 0.0117%. Gregson St (way 165260269) maxheight=12'4". | Haiku | Not reviewed |
| [LB-003](stage0/LB-003.md) engine language | Done | NC graph 758,090 nodes / 1.70M edges, 39 MB file. Bidirectional Dijkstra, 1,000 trips: Swift median 14.1 ms, 59 MB RSS; Python 147.5 ms, 658 MB. 0 mismatches. Recommend Swift engine, Python for data/ML. Rust pending (not installed). | Opus | Sonnet: pass |
| [LB-004](stage0/LB-004.md) travel-time data | Done | Picked Porto taxi (CC BY 4.0, exact GPS). Held-out June 2014, N=6,000: speed-limit-only MAE 390 s, MAPE 51.5% (2x too optimistic); one global factor: MAE 230 s, MAPE 29.7%. | Opus | Sonnet: pass |
| [LB-005](stage0/LB-005.md) TomTom terms | Partial | Free tier is monthly, not 2,500/day: e.g. traffic tiles 200K/mo, Flow Segment 20K/mo, Routing 20K/mo. Caching/storing/ML rules seen only in search snippets: no storing beyond Cache-Control; no use in shared ML datasets. Full terms need a signed-in read. | Sonnet | Sonnet: fail on rules 2-4, one fix round |
| [LB-006](stage0/LB-006.md) tiles and geocoding | Done | MapLibre Native iOS + Protomaps PMTiles per state + on-device SQLite FTS5 geocoder. NC geocoder measured 157 MB (46 MB gz, 1.33M rows); NC tiles extrapolated 360-650 MB. CarPlay maps entitlement needs Apple approval. | Sonnet | Sonnet: pass |
| [LB-007](stage0/LB-007.md) repo skeleton | Done | README, engine/ data/ ml/ app/ docs/interfaces/route.md, uv env. | Sonnet | Sonnet: pass |
