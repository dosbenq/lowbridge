# lowbridge

An open navigation engine, plus an iPhone/CarPlay app, whose routes depend on the vehicle
and the time of day: height, weight, width and length limits, truck bans and hour-based
restrictions. It is for people driving rental moving trucks, RVs and vans with trailers.
The engine itself is not machine learning; a small local language model (later stages)
turns a plain-language request into the vehicle and route rules. Routes are best effort.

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
