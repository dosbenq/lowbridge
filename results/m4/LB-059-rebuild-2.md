# App NC graph rebuild 2 (follow-up to #96)

Built from main after PR 129 (ferry boarding wait) with the LB-044 elevation cache:

`uv run python -m engine.build data/osm/north-carolina-latest.osm.pbf data/m5/north-carolina.graph --elevation data/lb044/terrain`

| | Value |
|---|---|
| Output | `data/m5/north-carolina.graph` (git-ignored) |
| Format | graph 1.3 (FEATURES, CURVATURE, GRADIENT) |
| Size | 282,405,412 bytes |
| Nodes / edges | 1,377,462 / 3,187,999 (includes car ferries) |
| Feature records | 82,586 |
| Build time | 528 s (read 342, assemble 181, of which elevation 133 and profiles 29), on a Mac shared with other jobs |
| Peak RSS | 2.7 GB |

`data/m4` is kept unchanged because other work still reads it; `app/scripts/sim_data.sh` and `app/README.md` now point at `data/m5`.

Check routes on the new graph (`lowbridge-route`, departure 2026-12-15T10:00 -05:00):

| Route | Duration | Distance | speed_limits ranges | road_features |
|---|---|---|---|---|
| Hatteras to Ocracoke (ferry) | 97.1 min | 24.2 mi | 6 | 2 |
| Bayview to Aurora (ferry) | 50.4 min | 3.9 mi | 1 | 0 |
| Downtown Durham to Duke | 4.1 min | 3.0 mi | 5 | 4 |

The ferry durations match results/m6/LB-101.md (97.1 and 50.5 min).
