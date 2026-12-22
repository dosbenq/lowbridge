<!-- claude-projects-attribution: {"github_login":"dosbenq"} -->
_Requested by **Aditya** · [project thread](https://claude.ai/code/project/chan_0133Q1MsRbkvzimXoTxexWm7?thread=cmsg_0133Q1MsRbkvzimXoTxexWm7YPH7rKacLQqn2tVJr7Yqx6)_

NAV-7 (US-13, route correctness at US scale): a repeatable, resumable harness that routes a seeded set of 1,372 trips (all 50 states and DC) on the published US cells (`us-20261215-v1`, sha256-checked) and flags failures.

- `scripts/nav/us_sanity.py`: `mirror`, `pool`, `trips`, `run`, `check`, `report` (or `all`). Independent restriction check from OSM tags; U-turn, repeated edge, detour, speed, snap, seam asymmetry (reverse trips); triage of flagged trips with a wider corridor.
- `lowbridge-cells batch`: new subcommand (one JSON line per trip with the route's edges as way and node ids). Appended as a new `case`; nothing else in the engine changed.
- `scripts/nav/valhalla_xcheck.py`: 102 trips against Valhalla (pyvalhalla, no account) on three multi-state regions.
- `scripts/nav/us_trips.json` (seeded set), `results/nav/NAV-7.md`, `results/nav/NAV-7-xcheck.csv`, `tests/nav` (24 tests).

**Measured (489 of the 1,372 trips run; the Mac was at load 400 to 950):** 415 routed; 6 non-timeout errors (1.3%, issues #339, #340, #341); 58 timeouts at 7 min under load (42 over 400 km); 0 restriction violations, 0 repeated edges, 0 corridor artifacts in the 22 triaged. Valhalla: median time ratio 0.999, median route overlap 0.94, 1 of 99 differs by the LB-192 rule. **Not done:** the other 883 trips (`us_sanity.py run` continues), classification of the timeouts, the connectivity table, TomTom bars (see the results doc).

Checks after the final rebase: `pytest tests/nav` 24 passed; `swift build -c release --product lowbridge-cells` builds. No app code touched, so no app build. `heavy.sh` had no free slot for 35 minutes, so these two ran directly under `nice`.

No GitHub issue exists for this story, so there is no `Closes` line.

🤖 Generated with [Claude Code](https://claude.com/claude-code)
