# WW-0a: NC map tiles streamed from a URL on the iPhone (#245)

Gate for worldwide maps on demand: does the map stay smooth when the North Carolina basemap is read over HTTPS
range requests instead of from the local file?

**Verdict: fail, by the letter of the gate. The cause is network wait on cellular, not drawing.**

- **Drawing passes everywhere.** No stall over 250 ms in any of the 9 runs (local, Wi-Fi or cellular). The worst
  frame or main-thread gap was 37 ms, and frame times were identical in all three modes.
- **Wi-Fi passes.** The map was fully drawn 0.17 to 0.79 s after each gesture.
- **Cellular misses "fully drawn within about 1 s after a gesture".**
  - Two of three runs were at or near the limit: 0.70 to 1.04 s.
  - One run took 6.5 s after the pan and 7.9 s after the pinch. Its median request time was 3.9 to 4.3 s, against
    0.3 s in the other cellular runs.
  - Cold start on cellular was 3.3 to 3.9 s, against 0.7 s on Wi-Fi and 0.2 s local.
  - The screen was never empty while it waited: coarser parent tiles and LB-078's underlay stayed drawn. What was
    missing was detail.
- **What would change the verdict.** The gap is network round trips: each tile read is a redirect plus a range
  request, and many reads are only revalidations. Removing them (see "Redirect and range findings") is the obvious
  next step before calling worldwide streaming a no-go. A retest from a redirect-free CDN, and with the
  revalidations avoided, would show whether cellular can meet 1 s.

## Setup

- iPhone 15 Pro (iPhone16,1), iOS 26.6.2, thermal state nominal, Low Power Mode off. Release build with the LB-078
  zoom fix in (LB-078 from its branch, since merged as #229). Voice muted. The cellular runs used the same build,
  with Wi-Fi switched off on the phone.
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
- `app/scripts/ww0_device_runs.sh` ran 3 local and 3 Wi-Fi runs, interleaved, unattended, then 3 cellular runs
  (`--cellular`), each checked to have seen a cellular path. The raw JSON is in
  `data/ww0/device/` (not committed).

## Results (medians of 3 runs each)

| | Local file | Streamed, Wi-Fi | Streamed, cellular | Pages (no redirect), Wi-Fi | Pages (no redirect), cellular |
|---|---|---|---|---|---|
| Cold start to fully drawn, from process start (from map view) | 0.21 s (0.12 s) | 0.71 s (0.63 s) | 3.47 s (3.38 s) | 0.87 s (0.77 s) | pending |
| Pinch z16→z8: median frame time | 16.7 ms | 16.7 ms | 16.7 ms | 16.7 ms | pending |
| Pinch z16→z8: worst stall | 22 ms | 21 ms | 21 ms | 22 ms | pending |
| Pinch z16→z8: fully drawn after the gesture | 0.42 s | 0.19 s | 1.04 s (0.70 to 7.86) | 0.12 s | pending |
| Fast pan Raleigh→Durham z13: worst stall | 36 ms | 34 ms | 34 ms | 37 ms | pending |
| Fast pan: fully drawn after the gesture | 0.72 s | 0.77 s | 0.89 s (0.84 to 6.55) | 0.75 s | pending |
| Longest time a probe point showed no tile (pan, pinch) | 0, 0 ms | 0, 0 ms | 0, 0 ms | 0, 500 ms (edge of the extract, see below) | pending |
| Bytes fetched per run | 0 | 4.7 MB | 4.2 MB | 3.2 MB (smaller area, see below) | pending |
| Requests per run (redirected) | 0 | 220 (208) | 177 (172) | 73 (0) | pending |
| Request time, median / p95 / max | – | 52 / 80 / 393 ms | 376 / 984 / 1490 ms (run 3: 2772 / 5113 / 6193) | 33 / 81 / 484 ms | pending |
| Stalls over 250 ms | 0 | 0 | 0 | 0 | pending |

Per run:

| run | cold s | pan worst ms | pan drawn +s | pinch median ms | pinch worst ms | pinch drawn +s | MB | requests |
|---|---|---|---|---|---|---|---|---|
| local 1 | 0.34 | 36 | 0.72 | 16.7 | 22 | 0.42 | 0 | 0 |
| local 2 | 0.21 | 36 | 0.72 | 16.7 | 22 | 0.44 | 0 | 0 |
| local 3 | 0.21 | 37 | 0.75 | 16.7 | 22 | 0.10 | 0 | 0 |
| Wi-Fi 1 | 0.88 | 34 | 0.77 | 16.7 | 21 | 0.17 | 4.7 | 222 |
| Wi-Fi 2 | 0.69 | 34 | 0.79 | 16.7 | 21 | 0.19 | 4.7 | 220 |
| Wi-Fi 3 | 0.71 | 33 | 0.77 | 16.7 | 20 | 0.19 | 4.7 | 217 |
| cellular 1 | 3.28 | 34 | 0.84 | 16.7 | 22 | 0.70 | 4.2 | 177 |
| cellular 2 | 3.89 | 34 | 0.89 | 16.7 | 21 | 1.04 | 4.3 | 180 |
| cellular 3 | 3.47 | 35 | 6.55 | 16.7 | 20 | 7.86 | 3.8 | 140 |
| Pages Wi-Fi 1 | 0.99 | 37 | 0.75 | 16.7 | 22 | 0.12 | 3.3 | 74 |
| Pages Wi-Fi 2 | 0.66 | 37 | 0.75 | 16.7 | 20 | 0.12 | 3.1 | 71 |
| Pages Wi-Fi 3 | 0.87 | 37 | 0.75 | 16.7 | 22 | 0.12 | 3.2 | 73 |
| Pages cellular 1 to 3 | pending | | | | | | | |

Reading:

- **Drawing.** Streaming does not change it. Frame times are identical (60 fps, worst 20 to 37 ms in both modes),
  because MapLibre fetches and parses tiles off the main and render threads.
- **Cold start.** It is the clearest cost: about 0.5 s more on Wi-Fi and about 3.3 s more on cellular. The first
  draw waits for the PMTiles header, the root directory and about 20 first tiles, each a ranged request behind a
  redirect. On cellular those 22 to 29 requests had a median of 0.4 to 0.6 s each.
- **After a gesture, on cellular.** Runs 1 and 2 drew within 0.70 to 1.04 s, close to Wi-Fi. In run 3 the
  cellular network slowed (requests 4 s each), so detail took 6.5 to 7.9 s while the frame rate stayed at 60 fps.
  The tail is network wait.
- **After a gesture, on Wi-Fi.** Times until the map is fully drawn are the same as local, within noise. The pan's 0.7 to
  0.8 s is parse and placement time in both modes. Streamed pinch finished sooner than local in these runs
  (0.19 s against 0.42 s), most likely because the streamed runs fetch from a cold start in a different order. It
  is not a real advantage.
- **Probes.** No probe point ever showed an empty map. While a tile loads, MapLibre keeps drawing the parent or
  child tile it already has, and LB-078's underlay sits underneath.

## WW-0b: the same test from GitHub Pages (no redirect)

Follow-up to the finding that every tile read from the release URL paid a `302`. The same NC file, cut to the
Triangle (bbox `-79.2,35.6,-78.3,36.2`, z0 to z14, 2,051 tiles, 28.2 MB, made with go-pmtiles 1.31.2 `extract`;
under GitHub's 100 MB file limit), is served from GitHub Pages (`gh-pages` branch, legacy build from the root).
The app reads it with `-streamurl` (the default URL is unchanged). Only the Wi-Fi runs are done so far: **the three
cellular runs are pending** (they need Wi-Fi off on the phone).

- **Pages answers range requests directly.** `GET` with `Range: bytes=0-126` returns `206`, `content-range:
  bytes 0-126/28178220`, no `Location`, zero redirects. Headers: `cache-control: max-age=600`, a strong `etag`,
  `accept-ranges: bytes`, `access-control-allow-origin: *`, served by Fastly.
- **Catch: Pages gzips `.pmtiles` and applies the range to the compressed stream.** For `application/octet-stream`
  (what `.pmtiles` is served as), a request with `Accept-Encoding: gzip` (which URLSession and MapLibre send) gets
  `content-encoding: gzip` and a `content-range` of a different total (the gzipped size), so every byte offset in
  the PMTiles directory is wrong. The first attempt failed this way: the map never drew (2 requests, cold start
  "not drawn"). Content types Fastly does not compress (`.zip`, `.png`, `.mp4`, `.gz`) return correct ranges, so the
  test file is published as `triangle.pmtiles.zip`. This matters for production: a host for a PMTiles archive must
  not compress it.
- **Test setup.** `STREAM_URL=<url> app/scripts/ww0_device_runs.sh --stream-only` builds, installs and does 3
  streamed Wi-Fi runs (`--cellular` then does the 3 cellular runs with that URL). Same bench, same camera. The bench
  camera stays inside the extract at z14 and z13 (Durham and Raleigh are well inside the bbox). The pinch ends at
  z8, whose view is wider than the extract, so tiles outside it do not exist: that is why the pinch shows a 500 ms
  "no tile" at the extract edge and 3.2 MB fetched against 4.7 MB. It is a property of the extract, not of the network.
  One run (Pages Wi-Fi 3) was made by an installed build that lacks the per-request "slowest" list added in this
  change; its other numbers are the same fields.

| Wi-Fi, streamed | Release asset (302) | Pages (no redirect) |
|---|---|---|
| Requests per run | 220, of which 208 redirected | 73, none redirected |
| Status codes | 206 and about 120 `304` revalidations | 206 only |
| Request time, median / p95 / max | 52 / 80 / 393 ms | 33 / 81 / 484 ms |
| Slowest requests (ms) | – | run 1: 555, 554, 162; run 2: 291, 290, 81; run 3: max 484 |
| Cold start (process start) | 0.71 s | 0.87 s (0.66 to 0.99) |
| Pinch / pan fully drawn after the gesture | 0.19 s / 0.77 s | 0.12 s / 0.75 s |
| Worst stall (pinch, pan) | 21, 34 ms | 22, 37 ms |
| Stalls over 250 ms | 0 | 0 |

- The redirect and the revalidations account for the request count: removing them cut a run from about 220
  requests to about 73, all `206`. On Wi-Fi the median request time was already small, so cold start and
  fully-drawn times are about the same (the slowest requests, 0.3 to 0.55 s, are the first two of a run, likely connection setup).
  The gain is expected to show on cellular, where each avoided hop is a round trip; that comparison is pending.
- Stalls: none over 250 ms, worst 37 ms, same as before.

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

## Rerunning

From the repo root, with the iPhone on the cable:

- Local and Wi-Fi (build, install, 6 runs):
  `DEVICE=<devicectl id> DEVELOPMENT_TEAM=<team> nohup app/scripts/ww0_device_runs.sh >/dev/null 2>&1 &`
- Cellular, with Wi-Fi off on the phone first:
  `DEVICE=<devicectl id> nohup app/scripts/ww0_device_runs.sh --cellular >/dev/null 2>&1 &`

Results go to `data/ww0/device/summary.md`, and the log to `data/ww0/device/run.log`.

WW-0b (a URL with no redirect): set `STREAM_URL=<https url of the file>` and add `--stream-only` (3 streamed Wi-Fi runs)
or `--cellular`. Results then go to `data/ww0b/device/`.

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
