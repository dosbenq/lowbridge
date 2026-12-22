# NAV-5: offline behaviour for the US (saved areas, save this trip, corridor prefetch, cache management)

Closes #299 (WW-14) and the rest of #294 (WW-9). All numbers below are from the iPhone 17 Pro simulator (iOS 27.2) over the real network
against the published set `us-20261215-v1` and the R2 basemap; the Mac was loaded by other agents, so seconds are indicative, bytes are exact.

## What was built

| Piece | Where |
|---|---|
| Pinned keys in `TileDiskCache`: own folder (Application Support, not backed up), outside the cap, not touched by `clear`, `remove(version:)`, eviction | `app/Regions` |
| `TileProvider`: pinned tile step (key `z/x/y`, no data version) before the cache; zero-length pin = "no tile here" | `app/Regions` |
| `OfflinePlanner` (area box, trip corridor, size before download), `CellDirectory`, `PMTilesReader.tileLength` (sizes from directories only) | `app/Regions` |
| `OfflineDownloader`: driving order, parallel limit, bytes per minute (`ByteBudget`), cellular guard (`DownloadPolicy`: Wi-Fi only for the far part, first 20 km always), resume by skipping what is pinned | `app/Regions` |
| `SavedAreaStore`: list on disk, ref-counted delete (a key another area holds stays), update of cells by sha256 (`cellUpdate`) | `app/Regions` |
| Offline maps screen (About): saved areas and trips with size, progress, pause, resume, delete; save an area (15 metros or around the map centre) with the size shown first; "Download on Wi-Fi only"; stored sizes, cap steppers for the map and road caches, clear | `OfflineMapsView.swift` |
| "Save this trip" under the route summary; visible roads state ("Roads for the rest of this trip are on your phone", "Roads loaded for the next N km. The rest waits for Wi-Fi.", "No signal. Roads are on your phone for the next N km.") in the route panel and while navigating | `OfflineMaps.swift`, `RoutePanel.swift` |
| `CorridorPrefetcher` replaces the one-cell-at-a-time prefetch at the two call sites in `Routing.swift` (`CellDirections.prefetch` is untouched, now unused) | `OfflineMaps.swift` |
| `-cellNetCutFile` now cuts tiles and the manifest too (it only cut cells before); `NetCut.blockedReads` counts refused reads | `TileSource.swift`, `CellSource.swift` |
| One shared cell cache instance for routing, saving and settings (`CellSource.sharedCache`, cap 300 MB, settable) | `CellSource.swift` |
| Offline chip on the map; reroute-needs-roads message; About text now says United States | `LowbridgeApp.swift`, `Routing.swift` |

## Measured on the simulator

Trip saved = basemap along the road (z0 to z14: 2.5 km either side at z12 and up, 6 km at z9 to z11, 20 km below; 8 km around both ends from z9) + the cells the
router itself loaded for the trip (found by routing again with the cache recording) + local cells 3 km either side of the line.

| Trip | km | Tiles | Cells | Saved MB (tiles + cells) | Save time |
|---|---|---|---|---|---|
| Durham to Charlotte | 232 | 945 | 26 | 56.1 (19.2 + 36.9) | 123 s |
| Area: Durham and Raleigh (about 60 by 70 km) | | 1,799 | 26 | 51.9 (26.8 + 25.1) | 112 s |

The route itself read 33.1 MB of cells cold (29 s). MB per 100 km for Durham to Charlotte: 24 MB saved per 100 km (8.3 tiles, 15.9 cells).

Corridor prefetch alone (local cells within 4 km of the line, nearest first, 4 at a time, 40 MB per minute): Durham to Charlotte plan 15.8 MB for 13 cells = **6.8 MB per 100 km**;
Durham to Asheville (361 km) 18.3 MB for 20 cells = **5.1 MB per 100 km**; Dallas to Fort Worth (52 km) 7.7 MB for 2 cells (big dense cells).

### Offline check (fresh launch, `-cellNetCutFile` present, nothing downloaded)

| Check | Result |
|---|---|
| Plan Durham to Charlotte | ok, 232.4 km, 15.9 s (decode and join; cells from disk) |
| Reroute from a point off the route | ok, 0.1 s |
| Draw the 945 saved tiles through `TileProvider` | 945 pinned, 0 network, 0 failed |
| Network reads refused while the checks ran | 0 |
| Area: 12 random routes inside Durham and Raleigh | **12 of 12 ok**, 2,553 saved tiles drawn: 2,553 pinned, 0 network, 0 failed |

(Four basemap reads were refused in the first launch before the checks started; none during them.)

### Cellular guard (`-forceCellular YES -downloadWifiOnly YES`, road cache emptied first)

| Trip | State shown | Fetched |
|---|---|---|
| Durham to Asheville, cellular | "Roads loaded for the next 116 km. The rest waits for Wi-Fi." | 0 MB (the first 20 km were already pinned from the saved trip) |
| Durham to Asheville, Wi-Fi | "Roads for the rest of this trip are on your phone" | 7.7 MB (the rest was already pinned) |
| Dallas to Fort Worth, cellular and Wi-Fi | ready | 7.7 MB both (both cells are within 20 km) |

The Wi-Fi-only rule is therefore shown to defer and to message, but not isolated on a trip that shares nothing with saved data; the unit test
`testDeferredOnCellularThenResumedOnWiFiFetchesOnlyTheRest` covers the split exactly (3 of 10 jobs at 0, 10, 20 km on cellular, the 7 others later on Wi-Fi).

### Tests

`swift test` in `app/Regions`: 99 tests, 0 failures (new: cap and LRU order, lowering the cap, pinned keys surviving evict/clear/remove, recording,
cellular guard 19.9/20/20.1 km, byte budget with a fake clock, deferral then resume, parallel limit, stop on no connection, ref-counted delete,
store across relaunch, area and trip plans, update by hash, pinned tile answers with no remote, a 300 km drive cut at the halfway point).

## Not done

- **Search is not saved.** NAV-4's shard cache API was not available on this branch; the pin API is generic (`TileDiskCache.pin(key, data)`) so shards can be pinned with the same store. Until then "search inside a saved area offline" works only with the NC region's search index.
- **The installed North Carolina region is not converted into a saved area**; it still lives under Regions and keeps working untouched.
- **Updating tiles by hash**: cells update by sha256 (`updateCells`, unit-tested planner, not exercised on a device); basemap tiles have no per-tile hash, a new basemap version means saving the area again.
- "Draw an area" on the map is not built: areas are 15 metro boxes and "around the map centre (25 km)".
- "Prepare my route now" prompt when Start is tapped on Wi-Fi: not built (the prefetch starts at Start; Save this trip is the explicit action).
- Not run: the full-length simulated drive with a cut at the halfway point of a 300 km drive on the phone (only the unit test above and the cut-and-plan check). The reroute offline check reroutes from a point 0.5 km off the route.
- The new screens were built and launched but not walked through by tapping; the checks above used the `-offlineBench save|guard|check` measuring mode.
- Searching while offline shows no new message (search is local; its failure text is NAV-4's).
- MapLibre's own ambient cache was not cleared between runs; the tile check goes through `TileProvider`, not through a drawn map.
