# Lowbridge

[![CI](https://github.com/dosbenq/lowbridge/actions/workflows/ci.yml/badge.svg)](https://github.com/dosbenq/lowbridge/actions/workflows/ci.yml)

An iPhone navigation app that knows how tall your vehicle is.

Consumer map apps route a rental truck like a car. Lowbridge takes the vehicle's height,
weight, width and length and keeps it off roads that can't fit it. Here is the same Durham
trip in two vehicles, at a railway bridge with 12 ft 4 in of clearance:

| Car: 0.1 mi, under the bridge | 13 ft truck: 1.3 mi, around it |
| :---: | :---: |
| <img src="results/m3/LB-030/gregson-car.png" width="260" alt="Lowbridge routing a car 0.1 miles straight down South Gregson Street"> | <img src="results/m3/LB-030/gregson-truck-13ft.png" width="260" alt="Lowbridge routing a 13 ft truck 1.3 miles around the South Gregson Street bridge, with a clearance warning"> |

**Status:** in development. The app runs on iPhone with an offline map of North Carolina. It
is not on the App Store.

## What it does

- **Vehicle limits:** height, weight, width, length and time-based bans filter every route.
  Presets cover a car, a van and three rental trucks, or you can enter your own numbers.
- **Lane guidance:** lane-aware instructions built from OpenStreetMap lane tags, with early
  warnings before lane traps.
- **Offline:** the map, place search and route engine all run on the phone.

The route engine is written in Swift. Road costs will use learned travel times and live
traffic, while the search itself stays deterministic and repeatable. Language models are kept
out of the core engine. Routes are best effort: always follow the signs on the road.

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

See [results/stage0.md](results/stage0.md).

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
