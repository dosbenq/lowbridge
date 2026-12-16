# WW-2: streamed tiles are the app's real map source (#284)

The map no longer reads a map file through MapLibre. It asks for ordinary `z/x/y` tiles, and a small tile reader of our own
answers each one in this order: **a saved offline area, then the on-phone disk cache, then the network** (range requests
on the US basemap in the R2 bucket). The bundled world skeleton (#282) sits under all of it. No setting is needed: the
app reads `world.json`, finds the US file and streams.

## How it works

| Piece | Where | What it does |
|---|---|---|
| `PMTilesReader` | `app/Regions` `PMTiles.swift` | PMTiles v3: header, root and leaf directories (gzip), Hilbert tile ids, tile bytes. Checked tile for tile against the reference python reader on the NC file (19 tiles, incl. absent ones). |
| `TileDiskCache` | `app/Regions` `TileDiskCache.swift` | One file per tile or directory, key `<version>/z/x/y`, default cap **500 MB**, least recently used first, survives relaunch, `remove(version:)`. |
| `TileProvider` | `app/Regions` `TileProvider.swift` | The order saved, cache, network; shares one fetch between simultaneous requests; empty (404) for a tile the file does not have; "unavailable" (MapLibre retries) when the network was needed and failed. |
| `TileSource`, `TileURLProtocol`, `HTTPByteSource` | `app/Lowbridge` `TileSource.swift` | The manifest (cached copy decides at launch, refreshed in the background), the URLProtocol on MapLibre's session, range reads pinned to the file's ETag with `If-Match`, the Map cache settings section. |

- **Saved area first** means: a tile inside the installed region's bounds is answered by the region file, even when that
  file has no tile for it (sea): no network for anything a saved area covers. The existing NC download and the regions
  code are untouched; `nc.pmtiles` is simply the saved area. The file is opened for each read only, so replacing a region
  still never leaves it open (#133).
- **Cold start does not wait for the network.** The style is built from the cached `world.json`; the first launch ever
  (no cache) starts with saved areas and the skeleton and switches when the manifest arrives. The header, root directory
  and leaf directories are cached on disk too, so a warm start finds tiles without a single request.
- **The known gap from PR 281 (stale directories when the file changes mid-session) is closed two ways.** A new
  version is a new folder in the bucket, hence a new tile URL and a fresh reader: MapLibre holds no directories at all
  any more, and the old version's cached pieces are removed. A file replaced under the same version (same URL) is
  caught by the ETag: range reads carry `If-Match`, a 412 drops that version's cache and directories, and the check at
  every manifest refresh compares size and ETag with the last run. Either way the style is rebuilt (`TileSource.changed`).
  Unit-tested at the provider level; not provoked end to end on a device (that needs a second upload under the same version).
- **Settings:** About > Map cache shows the size in use, a limit stepper (100 MB to 5 GB, default 500 MB) and a Clear
  button. Clear also empties MapLibre's own ambient copy. The privacy screen now says that map pieces are fetched from our
  server and what that server sees.
- **Not stored twice, mostly.** Tile responses carry `Cache-Control: max-age=300` and MapLibre keeps its own copy in its
  ambient cache (its default limit is 50 MB, and "Clear" empties it); the 500 MB cache here is the one that counts.

## Checks

- `swift test` in `app/Regions`: 74 tests, 0 failures (the new ones: PMTiles tile ids and directories, the real NC file
  against the reference reader, the disk cache LRU and versions, the provider order, offline with and without cache,
  one fetch for concurrent requests, directories cached for a warm start).
- Simulator (same runs as the iPhone, `-nosaved 1` means "ignore the saved area so the network path is measured"):
  - saved area on: 58 tiles from the saved area, 0 from the network.
  - warm cache, network unreachable (`-tilebase` pointed at a dead address): 60 tiles from the cache, 0 failures, the
    map draws and the pan and pinch run.
  - cold cache, network unreachable: every read fails (103) and MapLibre retries; the screen shows the skeleton, not blue
    (`img/WW-2-offline-cold.png`, z7 over North Carolina).
- Not checked on screen: the Map cache settings section (it builds and the numbers come from the same cache).

## iPhone 15 Pro, iOS 26.6.2, Release build, voice muted, Wi-Fi (same bench as #245: `-streambench`, Durham z14, pan Raleigh to Durham z13, pinch z16 to z8)

| | Cold cache (3 runs) | Warm cache (3 runs) | Saved area (1 run) | PR 281, Wi-Fi, no cache (GitHub release) | PR 281, local file |
|---|---|---|---|---|---|
| Cold start to fully drawn, from process start | **1.05, 1.06, 1.26 s** | **0.24 to 0.26 s** | 0.24 s | 0.71 s | 0.21 s |
| Fast pan: worst stall | 34 to 36 ms | 36 to 37 ms | 34 ms | 34 ms | 36 ms |
| Fast pan: fully drawn after the gesture | 0.69, 0.97, 1.10 s | 0.72 to 0.74 s | 0.74 s | 0.77 s | 0.72 s |
| Pinch z16 to z8: worst stall | 20 to 21 ms | 22 to 23 ms | 22 ms | 21 ms | 22 ms |
| Pinch: fully drawn after the gesture | 0.37 to 0.42 s | 0.15 to 0.16 s | 0.16 s | 0.19 s | 0.42 s |
| Stalls over 250 ms | 0 | 0 | 0 | 0 | 0 |
| Tiles from saved / cache / network | 0 / 1-2 / 34-41 | 0 / 60 / 0 | 58 / 2 / 0 | n.a. | n.a. |
| Bytes fetched | 3.3 MB | 0.08 MB (the manifest check) | 0.08 MB | 4.7 MB | 0 |
| Request time median / p95 | 226 to 239 / 543 to 689 ms | n.a. | n.a. | 52 / 80 ms | n.a. |

- **No stall over 250 ms anywhere** and the worst frame gap is the same as local (34 to 37 ms pan, 20 to 23 ms pinch).
- **Warm start is 0.25 s**, the figure the plan promised (local file 0.21 s). Saved area: 0.24 s.
- **Cold is slower than PR 281's Wi-Fi run (1.05 to 1.26 s against 0.71 s).** The cause is network round trips: median
  request 226 to 239 ms from the public r2.dev address against 52 ms from GitHub's CDN, and a cold read needs the
  header, a directory and the tile one after the other. A custom domain on Cloudflare's CDN (the open item in WW-1) is the
  lever; nothing here tries to hide it.
- Run 1 logged 12 failed tile reads (MapLibre retried and the map drew; runs 2 and 3: none). I did not find the cause; it
  is the first run after the install.
- Raw JSON is in `data/ww2/device/` (not committed).

## Open: cellular

The cellular runs need Wi-Fi switched off on the phone, which only Aditya can do. `scripts/ww/ww2_device_runs.sh
--cellular` runs 3 cold and 3 warm runs and writes them next to the Wi-Fi ones; the build is already on the phone. The
table above has no cellular column until then. PR 281's cellular cold start was 3.3 to 3.9 s; the cache is what should
bring the second launch back to about 0.25 s.

## Decisions and limits

- **The public bucket address is in the code** (`TileSource.publicBase`), the same r2.dev address already committed in
  `results/ww/WW-0.md`. It is a public read address, no key. It is the one place to change for a custom domain; `-tilebase
  <url>` overrides it for tests. Before anyone but Aditya uses the app it needs the custom domain with a long Cache-Control
  (open item from WW-1).
- One basemap file is used (the first `basemaps` entry with a `file`). A second country with its own file needs the reader
  to pick a file per tile area; not built, and not needed for the US.
- The old debug switch "Stream map tiles from URL" and `-streamtiles YES` still work and win over the new path, so the
  WW-0 benches stay reproducible.
- The new tile requests are not redirected, rate-limited by r2.dev: heavy use before the custom domain may hit that.
