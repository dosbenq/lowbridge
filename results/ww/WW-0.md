# WW-0a: NC map tiles streamed from a URL on the iPhone (#245)

Gate for worldwide maps on demand: does the map stay smooth when the North Carolina basemap is read over HTTPS
range requests instead of from the local file?

**Verdict so far: pass on Wi-Fi; cellular pending.** No stall over 250 ms in any streamed run, and the screen
was fully drawn 0.17 to 0.79 s after each gesture. The final verdict needs the three cellular runs (see "Cellular
run" below).

## Setup

- iPhone 15 Pro (iPhone16,1), iOS 26.6.2, thermal state nominal, Low Power Mode off. Release build with the LB-078
  zoom fix merged in (local branch `story/LB-078`, not yet merged as #229). Voice muted.
- Local: `nc-z14.pmtiles` in the app's Documents, as today. Streamed: the same file
  (372,156,626 bytes) on the prerelease `test-tiles-nc` on GitHub, `pmtiles://https://github.com/dosbenq/lowbridge/releases/download/test-tiles-nc/nc-z14.pmtiles`, maxzoom 14.
- `-streambench 1` (`app/Lowbridge/Lowbridge/StreamBench.swift`). Each run is a fresh app launch:
  1. **Cold start** at Durham z14. Times run from process start, and from map view creation, to the first fully
     drawn frame.
  2. **Fast pan** from Raleigh to Durham at z13 in 2 s (about 33 km, roughly 5 screen widths). The camera is set
     once a frame, then held until the map is idle with every tile drawn.
  3. **Pinch zoom-out** from z16 to z8 over Durham, using LB-078's scripted pinch: four strokes with flings through
     MapLibre's own pinch handler, then held until every tile is drawn.
- What is measured:
  - **Worst stall:** the largest gap between rendered frames while moving, or in the main-thread display link
    through the hold.
  - **No-tile:** the longest time any of the probe points (5 in the measured build, 9 in LB-078 as merged) showed no real tile.
  - **Drawn +s:** seconds from the end of the gesture until the map is idle.
  - **Network:** every request MapLibre made, through a metering URLSession with no HTTP cache, counting bytes,
    redirects and status codes.
- Before each streamed run the bench deletes MapLibre's ambient cache, so every run starts cold.
- `app/scripts/ww0_device_runs.sh` ran 3 local and 3 streamed runs, interleaved, unattended. The raw JSON is in
  `data/ww0/device/` (not committed).

## Results (medians of 3 runs each)

| | Local file | Streamed, Wi-Fi | Streamed, cellular |
|---|---|---|---|
| Cold start to fully drawn, from process start (from map view) | 0.21 s (0.12 s) | 0.71 s (0.63 s) | pending |
| Pinch z16→z8: median frame time | 16.7 ms | 16.7 ms | pending |
| Pinch z16→z8: worst stall | 22 ms | 21 ms | pending |
| Pinch z16→z8: fully drawn after the gesture | 0.42 s | 0.19 s | pending |
| Fast pan Raleigh→Durham z13: worst stall | 36 ms | 34 ms | pending |
| Fast pan: fully drawn after the gesture | 0.72 s | 0.77 s | pending |
| Longest time a probe point showed no tile (pan, pinch) | 0, 0 ms | 0, 0 ms | pending |
| Bytes fetched per run | 0 | 4.7 MB | pending |
| Requests per run (redirected) | 0 | 220 (208) | pending |
| Request time, median / p95 / max | – | 52 / 80 / 393 ms | pending |
| Stalls over 250 ms | 0 | 0 | pending |

Per run (all 6 runs within a few percent of each other):

| run | cold s | pan worst ms | pan drawn +s | pinch median ms | pinch worst ms | pinch drawn +s | MB | requests |
|---|---|---|---|---|---|---|---|---|
| local 1 | 0.34 | 36 | 0.72 | 16.7 | 22 | 0.42 | 0 | 0 |
| local 2 | 0.21 | 36 | 0.72 | 16.7 | 22 | 0.44 | 0 | 0 |
| local 3 | 0.21 | 37 | 0.75 | 16.7 | 22 | 0.10 | 0 | 0 |
| Wi-Fi 1 | 0.88 | 34 | 0.77 | 16.7 | 21 | 0.17 | 4.7 | 222 |
| Wi-Fi 2 | 0.69 | 34 | 0.79 | 16.7 | 21 | 0.19 | 4.7 | 220 |
| Wi-Fi 3 | 0.71 | 33 | 0.77 | 16.7 | 20 | 0.19 | 4.7 | 217 |

Reading:

- **Drawing.** Streaming does not change it. Frame times are identical (60 fps, worst 20 to 37 ms in both modes),
  because MapLibre fetches and parses tiles off the main and render threads.
- **Cold start.** It is the only clear cost: about 0.5 s more, for the PMTiles header, root directory and about
  20 first tiles, each a ranged request behind a redirect.
- **After a gesture.** Times until the map is fully drawn are the same as local, within noise. The pan's 0.7 to
  0.8 s is parse and placement time in both modes. Streamed pinch finished sooner than local in these runs
  (0.19 s against 0.42 s), most likely because the streamed runs fetch from a cold start in a different order. It
  is not a real advantage.
- **Probes.** No probe point ever showed an empty map. While a tile loads, MapLibre keeps drawing the parent or
  child tile it already has, and LB-078's underlay sits underneath.

## Redirect and range findings

- **Range requests work through the redirect.** Every tile and directory read came back `206` (86 to 88 a run) or
  `304`, never a `200`, so no run ever pulled the whole 372 MB file. NSURLSession follows GitHub's `302` and keeps
  the `Range` header.
- **The redirect is paid on every request.** MapLibre's PMTiles source keeps the `https://github.com/...` URL and
  does not remember the signed `release-assets.githubusercontent.com` location. Each range read is therefore two
  HTTP transactions: the `302` from github.com (`cache-control: no-cache`), then the blob. 208 of 220 requests a run
  were redirected; the rest were cancelled before the first response.
- **Cost of the redirect.** On Wi-Fi a whole request took a median 52 ms and p95 80 ms, including the redirect.
  Connection reuse was not measured. On cellular the hop adds at least one cellular round trip to every tile.
- **No expiry problem.** The signed URL has a short expiry (`se=`). Because it is fetched again for every
  request, expiry never matters.
- **Ambient cache revalidation.** MapLibre stores fetched ranges in its ambient cache (cache.db) and revalidates
  them with a conditional request when they are used again.
  - About 120 of the roughly 220 requests in each cold run were such `304` revalidations of ranges fetched moments
    earlier. These are most likely PMTiles directory reads (not broken down by range), for both the `pm` source and LB-078's `pm_low` underlay,
    which read the same file.
  - On the next launch, almost every read is a `304`. That saves bytes but not round trips.
- **Recommendation for worldwide hosting.** Serve the archive from a URL that answers range requests directly
  (Cloudflare R2 or another CDN with a custom domain), with a long `Cache-Control` so MapLibre's cache does not
  revalidate. That removes the redirect hop and most of the 304 round trips. GitHub releases are fine for this
  test, but not for production (no SLA, and the extra hop on every tile).

## Cellular run

Pending. It needs Aditya to switch Wi-Fi off on the iPhone, with the phone still on the cable to the Mac. Then run
from the repo root (device id from `xcrun devicectl list devices`):

```
DEVICE=<iPhone devicectl id> nohup app/scripts/ww0_device_runs.sh --cellular >/dev/null 2>&1 &
```

- **What it does.** It reuses the build already made under `data/ww0/DerivedData-device`, reinstalling it only if
  another build replaced it. It runs 3 streamed runs and keeps only those where the app saw a cellular path. It
  rewrites `data/ww0/device/summary.md` and logs to `data/ww0/device/run.log`.
- **Time.** About 2 minutes, plus up to 4 minutes if another agent's app was just launched on the phone.

**Gate:** pass if there is no stall over 250 ms in any streamed run and the map is fully drawn within about 1 s
after each gesture on cellular. Otherwise it fails, with the cause read from the request times (network wait)
against the local drawn times (drawing).

## Not done

- **Screen recordings** (an acceptance criterion). They could not be made unattended without driving the phone's
  screen. They are pending: Aditya can record one streamed pinch and one streamed pan with Control Center's screen
  recorder, using the debug setting below.

## The debug setting

- About › Debug › **Stream map tiles from URL**. It is off by default, applies on the next launch, and is stored
  under `streamtiles`; `-streamtiles YES` does the same at launch.
- When it is on, the basemap source (`pm`, and LB-078's `pm_low`) becomes the URL above, with the same `maxzoom` 14.
  Terrain stays local.
- The network meter is installed only when streaming or benchmarking. Normal users see no change.
- Map credits are unchanged: the source keeps the same OpenStreetMap and Protomaps attribution, and About is
  untouched apart from the new section.
