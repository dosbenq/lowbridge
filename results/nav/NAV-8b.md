# NAV-8b: hosted data in layers, and what trimming the core saves

Follow-up to NAV-8 (#330, merged). Nothing was uploaded or deleted; the only network use was range reads of the public basemap's directories (7.9 MB, 945 leaf directories) and the public search `manifest.json`.

## 1. Layers (design in docs/data-refresh.md, "Core and layers")

- **Core** = basemap 8.060 GB + routing cells 1.917 GB + `world.json` + the place list (2.7 MB, bundled in the app, so it costs no bucket space): **9.978 GB**. `refresh_us.py` prints the core size on every run, warns above 9.0 GB and refuses above 10.0 GB.
- **Layers** are optional (`required: false`), each with `id`, `version`, `kind`, `base`, `bytes`, `files` (sha256 and size), `min_app`, `credits`. Today one: `search-us` (`search/us-20261217-v1/`: `search.pmtiles`, `LICENSES.txt`, `manifest.json`; 2,055,853,769 B), staged from the public folder and checked against its own manifest. Address sources, house numbers, speeds, cameras, trip-planner data, terrain and territories are ids in the same shape.
- `world.json` schema 2 keeps every schema 1 key (the merged app reads `version`, `basemaps`, `cells` and the top-level `search`, which mirrors `search-us`); the manifest built over the real national cells is 86 KB.
- `layer-stage`, `verify --layer-id`, `layers`, `layer-remove` work on one layer: core files are not read, hashed or listed (tested: a core file is byte-identical after a layer is staged and removed, and the previous `world.json` is kept in `world.history/`). `layer-remove` deletes nothing; it lists what the owner may delete.
- **App** (`app/Regions`): `WorldManifest.core` and `.layers` decode; `LayerAvailability(manifest:appVersion:)` gives `.available`, `.missing`, `.needsNewerApp` or `.unknown` (no manifest yet is not "missing") and a ready message per layer (search: "Search for the whole United States is not available yet. The map and navigation work: tap the map to choose a place."), plus the credits owed for the layers on offer. A schema 1 manifest's `search` is read as the search layer. 102 Regions tests pass (1 new). NAV-4 consumes it from app/Search; I did not touch that package.
- Tests: `tests/test_refresh_us.py` 12 pass (v2 manifest keeps v1 keys, a layer is staged and removed without touching the core, size guard on a layer, a search pack from its manifest, plus the NAV-8 ones).

## 2. Per-zoom size of `20261215/us-basemap.pmtiles` (read from its directories; no tile downloaded)

`scripts/ww/pmtiles_zoom_sizes.py`: 5,049,266 addressed tiles, 3,592,118 distinct, tile data 8.052 GB (the sums add up to it, nothing hidden by sharing).

| Zoom | Tiles | MB | Share |
|---|--:|--:|--:|
| z0 to z6 | 191 | 5.7 | 0.1 % |
| z7 | 342 | 13.3 | 0.2 % |
| z8 | 1,150 | 32.6 | 0.4 % |
| z9 | 4,164 | 94.0 | 1.2 % |
| z10 | 15,733 | 203.1 | 2.5 % |
| z11 | 60,997 | 398.1 | 4.9 % |
| z12 | 239,674 | 975.3 | 12.1 % |
| z13 | 949,247 | 2,105.2 | 26.1 % |
| **z14** | **3,777,770** | **4,225.1** | **52.5 %** |

z14 is concentrated: the 15,271 zoom-10 areas (about 39 km across) that have z14 tiles, ranked by z14 bytes (the biggest are Los Angeles, Dallas, New York, Washington, Chicago, Phoenix, Denver, Boston, Seattle, Detroit; Durham ranks 43, Charlotte 49). Full ranking: `NAV-8b-zoom-sizes.json` (top 2,000).

## 3. Options and savings (core today 9.978 GB; target under 9.0)

| Option | z14 kept | Saves | Core after |
|---|--:|--:|--:|
| A. Drop z14 everywhere (max zoom 13) | 0 | **4.225 GB** | **5.75 GB** |
| B1. Keep z14 in the top 100 areas (about 100 metros' cores) | 0.51 GB | 3.71 GB | 6.27 GB |
| B2. top 400 | 1.22 GB | 3.01 GB | 6.97 GB |
| B3. top 800 | 1.71 GB | 2.52 GB | 7.46 GB |
| B4. top 1,600 | 2.30 GB | 1.93 GB | 8.05 GB |
| B5. top 3,031 (70 % of z14 bytes) | 2.96 GB | 1.27 GB | 8.71 GB |
| B6. top 3,934 (the most that still reaches 9.0) | 3.25 GB | 0.98 GB | 9.00 GB |
| B7. top 6,512 (90 % of z14 bytes) | 3.80 GB | 0.42 GB | 9.55 GB (not enough) |
| C. Drop z13 and z14 (max zoom 12) | 0 | 6.33 GB | 3.65 GB (the map is stretched from z12 past 12; not recommended) |

Reading: dropping the z14 level gets the core to 5.75 GB; keeping z14 only in the 400 biggest areas costs 1.22 GB of that and still leaves 7.0 GB. Under 9.0 needs only the last 11 % of z14 bytes outside the top 3,934 areas to go. Thinning needs a custom copy (go-pmtiles `extract` cuts by region and zoom for one region, not "z0 to 13 everywhere plus z14 in these areas"): read tiles by range from the current file and write the subset with the pmtiles writer, then `pmtiles verify`. Not done.

**What option A loses, seen.** Same camera, simulator of my own (muted, location granted with `simctl privacy`), release build; "after" is `-tilemaxzoom 13` (no tile past z13 is asked for, z13 tiles are stretched: the picture of a basemap without its z14 level). Script: `scripts/ww/trim_shots.sh`. A first run showed identical pictures because the launch argument arrives as a string and was read as an integer; fixed, and the images below are from the rebuilt app.

| Spot | Zoom | Before | After |
|---|---|---|---|
| Durham downtown | 14.5 | [before](img/NAV-8b-city-durham-z14.5-before.jpg) | [after](img/NAV-8b-city-durham-z14.5-after.jpg) |
| Durham downtown | 16 | [before](img/NAV-8b-city-durham-z16-before.jpg) | [after](img/NAV-8b-city-durham-z16-after.jpg) |
| Kinsley, Kansas (rural) | 14.5 | [before](img/NAV-8b-rural-kinsley-z14.5-before.jpg) | [after](img/NAV-8b-rural-kinsley-z14.5-after.jpg) |
| Kinsley, Kansas (rural) | 16 | [before](img/NAV-8b-rural-kinsley-z16-before.jpg) | [after](img/NAV-8b-rural-kinsley-z16-after.jpg) |

What I see: with z14 gone, the roads and building footprints are still drawn (stretched from z13), but street-name labels and small POIs and labels that appear at z14 are missing or fewer (Kinsley: "Marsh Avenue", "Kinsley Avenue", "East 7th/8th Street" and some buildings gone at z16; Durham at z14.5: the museum, the Central Park label and several street names gone), and shapes are coarser. In the rural spot the roads are still there, so navigation display remains usable; in a city the loss of names and POIs is the cost, which is why options B keep z14 in the metros. Durham itself (rank 43) is kept under B1 to B7, so its "after" shows what a metro would lose only if dropped.

What z14 holds in the Protomaps basemap (buildings, minor roads, small POIs, house-level labels) is from general knowledge of that tile schema, not from these files: the screenshots above show it for two spots.

## 4. Other ways under 9.0 GB, not measured

- The cells are 1.917 GB (local 1.623, mid 0.188, hw 0.103); trimming them hurts routing, so not first.
- A smaller basemap region (Alaska's remote area, the Aleutians, Hawaii's outer islands) has not been costed; the per-area ranking file lets that be done per z10 area.
- Re-extracting with a newer Protomaps build does not change the zoom split.
- Recommendation for the owner to decide after seeing screenshots: A (5.75 GB) if city detail at z14+ is not essential, else B2/B3 (7.0 to 7.5 GB) with z14 kept in the big metros.

## Not done

A thinned basemap (only the z14-removed look was simulated); Swift UI that shows `LayerAvailability` messages (the API is there; NAV-4 owns search, the About credits list is not wired); layer upload (nothing uploaded); the places list is not modelled in the manifest beyond an optional `core.places`.
