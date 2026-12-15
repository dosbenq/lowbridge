# lowbridge

[![CI](https://github.com/dosbenq/lowbridge/actions/workflows/ci.yml/badge.svg)](https://github.com/dosbenq/lowbridge/actions/workflows/ci.yml)

An open turn-by-turn navigation system for general drivers: a route engine plus an
iPhone/CarPlay app. The hero feature is lane-aware maneuver guidance, built from
OpenStreetMap lane tags, with early warnings before lane traps. Vehicle limits (height,
weight, width, length, time-based bans) are a routing filter. Road costs will use learned
travel times and live traffic, while the search itself stays deterministic and repeatable.
Language models are kept out of the core engine. Routes are best effort.

## Zero-cost, no-accounts rule

Everything costs nothing and needs no accounts or API keys for data. Every stage downloads
what it needs by itself. The only exceptions: optional live traffic (your own TomTom key)
and the $99/year Apple developer fee in the final stage.

## Setup

1. Install [uv](https://docs.astral.sh/uv/): `curl -LsSf https://astral.sh/uv/install.sh | sh`
2. From the repo root: `uv sync` (creates `.venv/` and installs the dependencies).
3. Downloaded data goes in `data/`. It is created by the stage scripts and is not in git.

## Folder map

- `engine/` route engine
- `data/` downloaded data (git-ignored; do not add files to git)
- `ml/` language-model work
- `app/` iPhone/CarPlay app
- `docs/interfaces/` interface docs (draft route request/response)
- `scripts/stage0/` Stage 0 measurement scripts
- `results/` measured results (tracked); `results/stage0/` per-story notes
- `PLAN.md` project plan

## Stage 0 results

See [results/stage0.md](results/stage0.md) (written when Stage 0 finishes).

## Data attribution

Map data © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors, available
under the Open Database License (ODbL). Files in `results/` that list roads or ways are
derived from it.

The iPhone app's basemap is built from [Protomaps](https://protomaps.com) PMTiles (OpenStreetMap
data). The app shows the credit on the map and in its About screen.

Travel-time results (`results/stage0/LB-004.md`, `results/m1/LB-015.md`) use the Porto taxi
trajectory dataset (CC BY 4.0).

Road gradients in graphs from format 1.3 on (`docs/interfaces/graph.md`) are sampled from
[AWS Terrain Tiles](https://registry.opendata.aws/terrain-tiles/) (Mapzen/Tilezen). Elevation
data: 3DEP, SRTM and GMTED2010, courtesy of the U.S. Geological Survey; see the full
[terrain tiles attribution](https://github.com/tilezen/joerd/blob/master/docs/attribution.md).
