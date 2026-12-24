# Monthly US data refresh and data layers (NAV-8, issue #300; layers: NAV-8b)

One script, `scripts/ww/refresh_us.py`, turns a Geofabrik extract date into a staged, verified release of the US data. **It never uploads.**
The upload is a separate step the owner approves, in the order printed in the release's `upload-plan.txt`, with `world.json` last.

```sh
python3 -I scripts/ww/refresh_us.py plan   --work data/refresh-2027-01 --date 270115            # dry run: the stages and what is done
python3 -I scripts/ww/refresh_us.py run    --work data/refresh-2027-01 --date 270115 [--territories] [--states a,b]
python3 -I scripts/ww/refresh_us.py verify --work data/refresh-2027-01
python3 -I scripts/ww/refresh_us.py status|rollback|prune --work data/refresh-2027-01
```

## Stages

| Stage | Tool | Result |
|---|---|---|
| osm | `us_cells.py fetch` | the Geofabrik extracts of `--date`, filtered, downloads deleted |
| timed | `timed_roads.py` | `timed_roads.txt`, the roads that change direction or close by the hour, **bundled into the app** (`engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/Resources/`), not uploaded |
| scc | `us_cells.py scc` | the national road-network decision (Alaska, Hawaii and the territories keep their islands) |
| cells | `us_cells.py cells` | zoom-6 blocks, one at a time |
| index | `us_cells.py index` | `cells.json` and the border check |
| components | `cell_components.py` | `cell-components.json`, **bundled into the app** (`MapAssets/`), not uploaded |
| highways | `highway_skeleton.py` | `us-highways.lbsk.xz`, the highway network long trips are planned with, **bundled into the app** (`MapAssets/`), not uploaded |
| pack | `pack_cells.py` | `local/mid/hw.pmtiles` + `cells.json` |
| basemap | reference | the basemap build already published (`data/ww1/<build>/world.json`); a new build is cut by `publish_basemap.sh` on its own schedule |
| manifest | this script | every object hashed, upload plan made, size guard applied, then `world.json` written **last** |

Resumable: a stage has a marker under `<work>/stages/<version>/`, and `us_cells.py` skips finished states and blocks, so a stopped run is
continued with the same command (the version is kept in `<work>/config.json` until a run completes). A work folder is for one date and one set of states; another date needs a new folder.

## What protects the live version

- The live manifest changes only when the owner uploads `world.json`, which is the last object. A run that stops anywhere leaves no `world.json` in the release.
- `verify` rehashes every staged file against `objects.json`, checks `world.json` still decodes with the fields the app needs, the border check, and that each level has its file.
- **Size guard:** the projected bucket size (the previous release's, or `--bucket-bytes`) must stay under `--max-bucket-gb` (default 30), else no manifest is written. A
  change of the cells' total size of more than `--max-drift` (default 50 %) against the previous release stops the run unless `--accept-drift`.
- **Skipping unchanged files:** an object with the same key and sha256 as the previous release (or a `--remote-listing`) is marked `keep`; the same key with other content is refused (published files are immutable).
- **Rollback:** `rollback` points the local index at the previous release and writes `releases/ROLLBACK-world.json`, the previous manifest. Putting that file in the bucket as `world.json`
  is the whole rollback, because the previous cells stay in the bucket for one cycle. `prune` only lists what the cycle after that can delete.

## world.json (schema 1, backward compatible)

`version` stays the basemap folder (the map's tile URLs are built from it). Added, all optional: `data_version`, `released_at`, `cells` (`version`, `base`, counts, files with sha256),
`search` (`version`, `index`, `shards`, `bytes`, `sha256`), `previous`. An older app ignores them; the new app (`WorldManifest` in `app/Regions`) reads them.
The app takes the cells version from the last manifest it fetched (`CellSource.version`; `-cellversion` still overrides, `CellSource.defaultVersion` is the fallback before the first fetch), and
About > Map data shows "Data version". The base URL of the bucket is the one value `TileSource.publicBase` (`-tilebase` overrides it); a custom domain is changing that line, nothing else.

**A refresh has two parts that must ship together:** the uploaded objects, and the app build's `cell-components.json`, `us-highways.lbsk.xz` and `timed_roads.txt` (made by the `components`, `highways` and `timed` stages).
The cells hold reversible roads, and only `timed_roads.txt` keeps routes off them: **bundle it before the new cells go live**, or a road made reversible since the old list is routed at any hour. Until those files
are bundled, a cells version newer than the build still routes, but the early "no road connects" answer uses the old table, and a long trip picks the highways it loads with the old network (with a wider margin).

## Territories and gaps

| Place | Decision | Why |
|---|---|---|
| Puerto Rico, US Virgin Islands | **In**, with `--territories` (cells, coverage shape, basemap region) | Geofabrik serves them with the state URL pattern; measured in `results/nav/NAV-8.md`. They are islands: kept as their own networks like Hawaii. The basemap extract must be re-cut for the new region (`TERRITORIES=1 make_us_region.py`), which is the one large step |
| Guam, Northern Marianas, American Samoa | **Out** for now | One 5.4 MB Geofabrik extract (`american-oceania`) across the antimeridian; no search data, no basemap region. Cheap in data, but three more island networks to check and no users yet |
| Alaska, Hawaii | In | No road to the lower 48 in our data (Alaska's link is through Canada). The app says so (`Landmass.noRoadNote`) |
| DC | In, no special case | |

## Data QA

`scripts/ww/qa_coverage.py` counts, per state, road ways, restriction relations, lane and maxspeed tags, and joins the search build's place counts:
[results/nav/NAV-8-coverage.md](../results/nav/NAV-8-coverage.md). States with a ratio under half the national median are flagged; a flag means "look", not "wrong".


## Core and layers (world.json schema 2)

The hosted data is split so that what navigation needs stays under the Cloudflare free tier (10 GB) and everything else can be added or removed alone.

- **Core**: the US basemap (`20261215/us-basemap.pmtiles`, 8.060 GB), the routing cells (`cells/<version>/`, 1.917 GB), `world.json`, and the place list (states, cities, ZIPs; 2.7 MB, bundled in the app, so it costs no bucket space). Today 9.978 GB; `refresh_us.py` prints the core size on every run, warns above `--core-target-gb` (9.0) and refuses above `--core-max-gb` (10.0).
- **Layers**: each has its own folder, version, files with sha256 and size, `required: false`, `min_app` and `credits`. Today: `search-us` (`search/us-20261217-v1/`: `search.pmtiles`, `LICENSES.txt`, `manifest.json`, 2.056 GB). Planned ids: one `addresses-<source>` per added address source (separable and credited, so one can be dropped), `house-numbers`, `speeds`, `cameras`, `trip-planner`, `terrain`, `territories`.

```jsonc
{ "schema": 2,
  "version": "20261215",            // schema 1 keys stay: basemap folder (tile URLs), basemaps[], cells{}, and a `search` mirror of the search-us layer
  "core":   { "version": "us-20261215-v1", "bytes": 9977521691, "cells_version": "us-20261215-v1", "places": { "file": "...", "bytes": 2700000 } },
  "layers": [ { "id": "search-us", "version": "us-20261217-v1", "kind": "search", "base": "search/us-20261217-v1/", "bytes": 2055853769,
                "required": false, "min_app": "1.0", "credits": ["..."], "files": [ { "file": "manifest.json", "bytes": 0, "sha256": "..." } ], "main": "search.pmtiles" } ] }
```

```sh
# stage or replace a layer (a pack folder, or the https folder of a pack already uploaded); core files are not read, hashed or listed
python3 -I scripts/ww/refresh_us.py layer-stage  --work W --layer-id search-us --layer-dir <pack dir|url> --layer-version <v> --title "US search" --min-app 1.0 --credit "..." --bucket-bytes N [--in-bucket]
python3 -I scripts/ww/refresh_us.py verify       --work W --layer-id search-us     # rehash that layer only, check world.json lists it
python3 -I scripts/ww/refresh_us.py layers       --work W
python3 -I scripts/ww/refresh_us.py layer-remove --work W --layer-id search-us     # drops it from world.json, lists what the owner may delete; deletes nothing
```

A layer change rewrites only `world.json` (the previous one is kept in `releases/<core>/world.history/`); the layer's own `objects.json` and `upload-plan.txt` list its objects. The core stage (`run`) puts the staged layers into the manifest it writes, and never stages or uploads one.
The owner uploads the layer's objects first and `world.json` last, so a layer is invisible until the manifest names it.

**In the app** (`LayerAvailability`, app/Regions): `state(of:)` is `.available(version)`, `.missing`, `.needsNewerApp(minApp)` or `.unknown` (no manifest yet, e.g. first launch offline: nothing is claimed missing); `message(for:)` is the text to show when a feature needs a layer that is not there ("Search for the whole United States is not available yet. The map and navigation work: tap the map to choose a place."); `credits` lists what About owes for the layers on offer, so dropping a source drops its credit. A schema 1 manifest's top-level `search` is read as the `search-us` layer.

## Trimming the core

Measured in [results/nav/NAV-8b.md](../results/nav/NAV-8b.md): the basemap's per-zoom bytes (`scripts/ww/pmtiles_zoom_sizes.py`, directory reads only) and what each option saves. `-tilemaxzoom 13` (debug launch argument) shows the map as it would look with the z14 level removed.
