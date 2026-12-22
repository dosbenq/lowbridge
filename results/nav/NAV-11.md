# NAV-11: map content and style at US scale (US-20, US-22)

Branch `story/NAV-11`. Basemap: the hosted US build `20261215` (Protomaps v4.15.2), read through the app's normal tile path. Nothing was uploaded.

## What changed

| Area | Change |
|---|---|
| POIs (US-20) | 16 category layers from z14: icons by category as SDF glyphs, tinted from new `Theme.poi*` tokens (light and dark values), halo in the palette's halo colour, name labels, collision (one symbol layer per start zoom, bigger places placed first). Only named POIs are drawn. |
| Areas (US-20) | Airports, hospitals, universities and colleges, schools, retail areas filled; runways and taxiways drawn (`kind: aeroway` roads were not drawn at all before). |
| One-way arrows (US-20) | `oneway` layer from z16.5 on minor and major roads; `-1` ways are flipped. |
| Bridges and tunnels (US-20) | Bridges redrawn above other roads with a heavier casing; tunnels veiled with a dashed land-colour overlay. |
| Shields (US-22) | Interstate (`US:I`, also `:Alternate` etc.), US route (`US:US`, white shield) and state route (`US:` + state code, white oval) each have their own sprite for 1 to 5 characters, plus night copies. Other networks keep the generic shield. |
| Glyphs (US-22) | New range 512-767 (okina U+02BB and the modifier apostrophes), built from glyphs already in the bundle by `scripts/nav11/make_glyph_range.py`. Without it Hawaiian names lost their okina. |
| Sprites | `app/scripts/make_sprite.py` now also builds the shields and 17 SDF glyphs (`poi-*`, `oneway`), 1x and 2x. |
| Test | `tests/test_nav11_sprite.py` (4 tests, pass): every icon the style names exists in the 1x and 2x sprite, SDF flag set, shields and night copies present, PNG covers the index, okina range present. |

## Review: 30 locations, day and night

`results/nav/img/NAV-11-review-01.jpg` to `-05.jpg`: 40 light and dark pairs (80 screenshots, 30 locations, 1 to 4 zooms each, z8 to z17). Locations are listed in `scripts/nav11/locations.txt`: New York, Los Angeles, Chicago, Chapel Hill (small town), west Texas (rural), Anchorage, Honolulu, LAX, Houston medical centre, DFW, San Francisco, Seattle, Miami, Denver, Phoenix, Boston, Chinle on the Navajo Nation, San Antonio, El Paso, Fairbanks, Juneau, Hilo, Kahului, Yellowstone, Moab, Big Sur, Nashville, rural I-95 in NC, LA Chinatown at z17, New Orleans. Taken on an iPhone 17 simulator (iOS 27.2), `scripts/nav11/shoot.sh`. The first 20 locations were shot on the first build; after the review found unnamed grey dots, the build was changed (below) and the last 10 locations were shot on it.

### Defects found and fixed

| Defect | Fix |
|---|---|
| Whole Manhattan and downtown LA tinted as one beige "shopping" blanket (`commercial` landuse) | Only `retail` is filled |
| Unnamed grey dots (civic and parking POIs with no name) at z16 | POIs require a `name` |
| Hawaiian okina missing from names (glyph range not bundled) | Range 512-767 added; Honolulu "Nu'uanu", "Kaka'ako" verified in light and dark |
| US and state routes drawn with the generic grey shield | Own sprites (visible on LA, Chapel Hill, Anchorage, Honolulu, Nashville, Juneau) |
| Runways and taxiways not drawn at airports | Added (LAX, DFW) |

### Found but not fixed

- **Native lands**: the basemap has no reservation polygons or labels (Chinle view: road and town labels only). Needs a data source.
- **House numbers at z17**: not possible with this basemap. Checked 38 z14 tiles across the US: `buildings` carries only `sort_rank`, `kind`, `height`, `kind_detail`, `min_height`, `layer`; no POI has an `addr*` key. Needs an address source in the tile build (Overture addresses) or a z15 build; both are Mac and upload work, not style work.
- **EV chargers and rest areas**: the layers and icons exist, but the data is almost empty: 1 `charging_station` and 1 `rest_area` in 38 tiles sampled. Same for `ice_cream`, `national_park` and `camp_site` (0 hits).
- Dense NYC at z15 shows many hotel and theatre icons; collision keeps it legible, but a driver-density pass (fewer kinds while driving) is a design call.
- Long neighbourhood names (for example Franklin-Rosemary Historic District in Chapel Hill) wrap to 4 lines at z13; not changed.
- Combining marks (range 768-1023, Navajo tone marks) are still not bundled; precomposed letters render.
- Unverified by screenshots: Spanish-name behaviour (the style prefers `name:en`, then `name`); no Spanish-majority US area was in the 30. Puerto Rico is not in the basemap.

## Done-when, honestly

| Item | Status |
|---|---|
| POI icons by category from z14, collision handling, tint from Theme tokens | Done (screenshots) |
| Airports, hospitals, universities, shopping areas drawn | Done: airport fill with runways and taxiways (LAX, DFW), hospital icons (Houston); the hospital fill tint is faint and the retail fill is rare in the data, so shopping areas read mostly through mall icons |
| One-way arrows at z17 | Done (LA Chinatown, NYC z17) |
| House numbers at z17 | **Not done**: no address data in the tiles (see above) |
| fps on iPhone 15 Pro, no stall over 250 ms on pinch z16 to z8 | **Not measured.** Needs the device; the simulator under this load (load average 440 to 680 from other agents) gives no usable number. The layer count rose by about 25 symbol, fill and line layers. Owed to Aditya: run `-bench` (PinchBench) on this branch and on main. |
| 30-location day and night review written up, defects fixed | Done (this file, sheets) |
| US route and state route shields have own sprites | Done |

Load note: every screenshot was taken with the Mac heavily loaded by other agents; screenshots are not timing evidence.
