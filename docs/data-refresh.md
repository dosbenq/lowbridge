# Monthly US data refresh (NAV-8, issue #300)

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
| scc | `us_cells.py scc` | the national road-network decision (Alaska, Hawaii and the territories keep their islands) |
| cells | `us_cells.py cells` | zoom-6 blocks, one at a time |
| index | `us_cells.py index` | `cells.json` and the border check |
| components | `cell_components.py` | `cell-components.json`, **bundled into the app** (`MapAssets/`), not uploaded |
| pack | `pack_cells.py` | `local/mid/hw.pmtiles` + `cells.json` |
| search | reference | the sharded search set built by the search pipeline (`data/ussearch/out-us`): checked against its own `shards.json`, hashed, listed. **Not rebuilt here.** |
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

**A refresh has two parts that must ship together:** the uploaded objects, and the app build's `cell-components.json` (made by the `components` stage). Until the components file
is bundled, a cells version newer than the build still routes, but the early "no road connects" answer uses the old table.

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
