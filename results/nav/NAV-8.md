# NAV-8: US data refresh pipeline, coverage gaps and data QA

Scope: issue #300 (WW-15) and gaps US-05 and US-08. Pipeline: `scripts/ww/refresh_us.py`, documented in [docs/data-refresh.md](../../docs/data-refresh.md).
**Nothing was uploaded or deleted in the bucket.** The Mac was heavily loaded by other agents throughout (load average 40 to 850), so all wall times below are inflated.

## 1. The pipeline, run end to end on two small states

`plan` (dry run) and `run` on Delaware + DC (`--states delaware,district-of-columbia`, OSM extracts of 2026-12-15 fetched from Geofabrik):

| Stage | Seconds (loaded Mac) | Result |
|---|--:|---|
| osm | 88 | 2 extracts, 22 + 21 MB downloaded, 6 + 2 MB kept |
| scc | 90 | |
| cells | 182 | 18 cells (15 local, 2 mid, 1 hw), 107,616 nodes, 252,663 edges |
| index (border check) | 17 | 0 border edges without a target |
| components | 20 | `cell-components.json`, 1 component |
| pack | 1 | local 4.54 MB, mid 0.63 MB, hw 0.41 MB, cells.json 5.5 KB |
| search | 0 | the existing national shard set checked against its `shards.json` (2,414 shards, all sizes; with `--hash-search` all sha256) |
| basemap | 0 | the published build `20261215`, referenced |
| manifest | 1 | `world.json` 85 KB, written last; size guard: 10.81 GB after, limit 30 |

What was exercised: a second release of the same work folder (`us-20261215-v2`) with the unchanged parts skipped by their markers; a file corrupted by one byte is caught by `verify`;
an interrupted run (manifest deleted) resumes with the same command and does not treat its own earlier objects as the bucket's; `rollback` writes the previous manifest and moves the pointer; `prune` lists only releases older than the previous one.
Python tests: `test_us_cells.py`, `test_cells_v1.py` and the new file, 31 passed (18 min under load; the 8 new ones take under a second). New tests, `tests/test_refresh_us.py` (8: versions, upload plan, size guard, drift, manifest compatibility, hash cache, rollback, prune), all pass.

### The same pipeline over the real national data (adopting WW-20's build, `--tool-dir data/ww20`)

Packing the 10,350 existing cells reproduces the published files byte for byte as far as checked: `cells.json` sha256 equals the public file's, and the sizes of `local`, `mid` and `hw.pmtiles` equal the public Content-Length
(1,623,166,966 / 188,371,235 / 102,812,901). So a release over these cells marks them `keep`. The release this produced, with only the search and a new `world.json` to add:

| Object | Bytes | Action |
|---|--:|---|
| `cells/us-20261215-v1/{local,mid,hw}.pmtiles`, `cells.json` | 1,917,325,053 (1.92 GB) | keep (already in the bucket) |
| `20261215/us-basemap.pmtiles` | 8,060,096,638 | keep |
| `search/us-20261217-v1/shards/**` (2,414 files) + `shards.json` | 2,055,126,532 + 727,237 | upload, **if** NAV-4 finds they are not already there |
| `world.json` | 85,756 | upload last, `Cache-Control: public, max-age=300` |

Projected bucket: 10.83 GB now, 12.89 GB after, about **$0.04 a month** beyond the free 10 GB (R2 storage $0.015/GB-month, egress free, as I remember Cloudflare's price list: check it before relying on it).
The staged files are in `data/nav8/us-real/releases/us-20261215-v1/` (on the Mac; not in git).

Upload commands for the owner (run from the repo root; credentials come from `data/r2.env` and are not printed; shards first, `world.json` last):

```sh
set -a; . data/r2.env; set +a
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto \
       AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
V=search/us-20261217-v1
aws s3 sync data/ussearch/out-us/shards "s3://$R2_BUCKET/$V/shards" --endpoint-url "$R2_ENDPOINT" --no-progress \
    --cache-control "public, max-age=31536000, immutable"
aws s3 cp data/ussearch/out-us/shards.json "s3://$R2_BUCKET/$V/shards.json" --endpoint-url "$R2_ENDPOINT" --no-progress \
    --cache-control "public, max-age=31536000, immutable"
# then read a few back through the public address and compare sha256 with shards.json, then:
aws s3 cp data/nav8/us-real/releases/us-20261215-v1/world.json "s3://$R2_BUCKET/world.json" --endpoint-url "$R2_ENDPOINT" \
    --content-type application/json --cache-control "public, max-age=300" --no-progress
```

2,415 PUT requests (R2 free tier: 1 million a month). The search version name `us-20261217-v1` is my choice from the build date; NAV-4 owns the search layout and may change `--search-version`. The app has no search-shard client yet, so
this `world.json` only adds fields an old or current app ignores (tested: `testManifestWithCellsAndSearch`). Rollback is re-uploading the previous `world.json`.

## 2. App side (thin)

- `WorldManifest` reads optional `data_version`, `released_at`, `cells`, `search`; an old manifest and a manifest with unknown keys both decode (Regions tests: 82 pass, 2 new).
- `CellSource.version`: `-cellversion`, else the cells version in the last fetched `world.json`, else the built-in `us-20261215-v1`. About > Map data shows "Data version" (manifest data version and basemap build).
- **Base URL** stays one value, `TileSource.publicBase` (`-tilebase` overrides). No domain is baked in anywhere new.
- `Landmass` (Regions): a `no_road_connection` between Alaska and the lower 48 now says it is linked only through Canada and Lowbridge covers US roads only; between islands (Hawaii, Puerto Rico, Virgin Islands) it names the places. Wired at the two `CellDirections.message` call sites in `Routing.swift`.
- **Not done on the app side:** a fresh install still has no search data: the search shard client is NAV-4's. The About text still says "North Carolina" (US-03's file region; left alone to avoid a conflict).
  The bundled `world.default.json` was not regenerated, so offline first launch has no territory coverage; the first manifest fetch replaces it.
- App target: `xcodebuild` for the iOS Simulator (generic destination) **BUILD SUCCEEDED** with these changes; app UI not run on a simulator.

## 3. Territories

Built with the same pipeline (`--states puerto-rico,us-virgin-islands`, `us_cells.py` now knows them as island networks):

| | Result |
|---|---|
| Extracts | Puerto Rico 74.6 MB (11 MB filtered), US Virgin Islands 3 MB (1 MB) |
| Network | 153,620 ways; kept components 239,781 nodes (Puerto Rico), 6,313 and 5,291 (St Croix and St Thomas, as far as I can tell: not checked on a map), 244 |
| Cells | 31 (24 local, 6 mid, 1 hw), 251,629 nodes, 558,863 edges, border check 2,654 edges and 0 missing |
| Size | local 9.48 MB, mid 0.83 MB, hw 0.44 MB, cells.json 9 KB: **10.75 MB** |
| Time (loaded Mac) | fetch 415 s, scc 73 s, cells 379 s (one block, 987 MB peak), 7.5 minutes of compute in all |

**Decision: Puerto Rico and the US Virgin Islands are IN** (cheap: 0.6 % of the national cell size; the cost is the basemap region). **Guam, the Northern Marianas and American Samoa are OUT** for now (one 5.4 MB `american-oceania` extract across the antimeridian, no search data, no users; cheap to add later).
`TERRITORIES=1 make_us_region.py` produces the coverage shape with both included (bounds now reach 17.63 N). What it needs and I did not do:

- Cells: they are separate zoom-6 blocks, so they go into the next monthly national build (`--territories`); they cannot be appended to the published `local.pmtiles`. A new cells version duplicates 1.92 GB in the bucket for one cycle.
- Basemap: the Protomaps extract region must be re-cut with them (8 GB file re-extracted, about 12 GB of disk). Added size estimated at about 65 MB, scaled from the extract sizes (PR 74.6 MB against NC's 432 MB, whose z14 tiles are 372 MB). An estimate, not a measurement.
- Search: no places or addresses for them in the shard set.
- Alaska and Hawaii: already in the cells (WW-20) with the message above. DC: in, nothing special.

## 4. Data QA: counts per state

[results/nav/NAV-8-coverage.md](NAV-8-coverage.md) (and `.json`), made by `scripts/ww/qa_coverage.py` from the filtered extracts and the search build's counts.
Columns: car road ways, restriction relations, share of motorway to secondary roads with a `lanes` tag and with `maxspeed`, search places per 1,000 residents (2020 census). A flag means under half the national median.
Counts are OSM ways and relations, not kilometres, and "expected" is the cross-state median: this finds outliers, not absolute errors.

- **Flagged (9 of 51):** restrictions per 1,000 ways are low in Wyoming (2.7), Iowa (2.9), Montana (3.4), West Virginia (4.4), Mississippi (5.4), Alaska (6.2), Maine (7.7) and Kentucky (8.0) against a median of 16.3;
  Hawaii has 61 search places per 1,000 residents against a median of 141. Low restriction density is partly real (fewer signalised junctions in rural states), so these are the states to look at first, not proven gaps.
- **Weak tags nationally:** `maxspeed` is on only 56 % of major roads (median) and under 40 % in Rhode Island (30 %), Arkansas (31 %), Tennessee (33 %), West Virginia (35 %), Connecticut (36 %) and Kentucky (34 %): speed limits there come from road class defaults in our costs. `lanes` is on 77 % of major roads; lowest Iowa (48 %), Arkansas (57 %), Louisiana (59 %).
- Search: Maine (579) and Vermont (632) per 1,000 residents are the highest, seasonal and small populations; Hawaii (61), New Jersey (87), Tennessee (89) and Michigan (90) the lowest.

## 5. Elevation and shape files: estimate only, nothing built

NC's 176 local cells have 12.4 MB of `.shape.xz` (curvature and gradient) against 67.4 MB of cells: +18 %. Scaled to the US local level (1,623 MB): about **+0.3 GB** in the bucket (about $0.005 a month), 2,414 more requests per fetch pattern.
Not measured: build time and the AWS Terrain Tiles download for the whole US (the NC build fetched its tiles for NC only), and the routing does not read shape files today, so there is no benefit until a feature uses them. Recommendation: not now.

## 6. Cost and shed plan (cap $5 a month)

Bucket now 10.83 GB: basemap 8.06, US cells 1.92, NC duplicates about 0.85. R2 free tier: 10 GB-month storage, 1 M writes and 10 M reads a month, no egress charge (verify current prices). Storage beyond that is $0.015 per GB-month; reads beyond $0.36 per million.

| State of the bucket | GB | Storage cost |
|---|--:|--:|
| Now | 10.83 | $0.01 |
| + search shards | 12.89 | $0.04 |
| + next refresh while the previous cycle is kept (cells 1.92 and search 2.06 twice, plus territories) | about 17 | $0.10 |
| After `prune` of the old version | about 13 | $0.05 |

Storage is not what threatens $5; **reads** are. Past 10 M reads a month each further million costs $0.36, so $5 buys about 14 M extra reads. A map session is hundreds of range reads, so the free tier covers tens of thousands of sessions a month; the cap is reached around 24 M reads. Watch the request count (US-07).

Shed plan to stay inside the free tier (10 GB), cheapest first, only if wanted:
1. NC duplicates (`nc-z14.pmtiles`, the NC cells set): -0.85 GB, already superseded by the national sets. Cheap and safe once no installed build reads them. Leaves 9.98 GB without search.
2. Do not keep the previous cycle's search and cells: saves about 4 GB at peak, but a rollback then needs a rebuild instead of one manifest upload.
3. Basemap maximum zoom 14 to 13: the largest lever (the basemap is 74 % of the bucket); not measured here (needs `pmtiles extract --dry-run`), so no figure. It costs detail at the closest zoom.
4. Search: drop address points for the smallest states or the Overture places: not measured per type here.
With 1 only, search added makes 12.04 GB and the bill is $0.03 a month, which is why I recommend paying it rather than shedding anything now.

## Not done

- No upload of anything; search upload status unknown (NAV-4).
- The territories are not in any published set; the basemap is not re-cut; Guam and the others are out.
- The search stage references NAV-4's shard set; layout names (`search/<version>/shards/...`) are mine and unreviewed by NAV-4. No search client in the app.
- `cell-components.json` of the real national build was not regenerated (6 minutes, 5 GB); the one bundled in the app is WW-20's.
- No full monthly run was done (8 hours of machine time per WW-20); the two-state run and the adoption of WW-20's tree are what was exercised.
- The `components` hand-off (bundling the file into `MapAssets` per release) is manual.
