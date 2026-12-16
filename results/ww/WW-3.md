# WW-3: world skeleton (zoom 0 to 6) bundled in the app (#282)

The map now opens anywhere on Earth. A 45 MB file built into the app holds the whole planet at zoom 0 to 6. It sits
under the regional or streamed tiles in every look, so zooming out from street level never shows an empty blue map.

## The file

- Source: Protomaps basemap v4.15.2, planet build `20261215`, cut with go-pmtiles 1.31.2:
  `pmtiles extract https://build.protomaps.com/20261215.pmtiles world-z6.pmtiles --maxzoom=6`
  (`scripts/ww/make_skeleton.sh`).
- **Real size: 45,193,337 bytes (43.1 MiB)**, 3,399 tile entries, 2.2 s to cut. Under the 100 MB line, so zoom 0 to 6
  stays (the z0 to 5 fallback is not needed).
- App size: **+45.2 MB** in the bundle. The tiles are already gzip-compressed, so the download size grows by about the
  same amount. The file is committed at `app/Lowbridge/Lowbridge/MapAssets/world-z6.pmtiles`, so it adds 43 MiB to
  the repository's history once. A newer planet build means a new commit of the same size (plan a refresh rarely).

## What changed in the app

- `MapStyle.swift`: a second vector source `world` (`pmtiles://file://<bundle>/MapAssets/world-z6.pmtiles`, maxzoom 6)
  and a block of `*_low` layers drawn first: land, water, forest, country borders (to z10), highways from z4, major
  roads from z7, country, state and city labels (English, `name:en` with the local name as fallback). All looks share
  these through `MapStyle`. It replaces LB-078's underlay (the regional file read to z5), which ended at the file's
  box; the benchmark probes still find it through the same layer ids (`earth_low`, `water_low`).
- `MapView.swift`: minimum zoom 5 to 0, so the whole globe can be reached.
- Credits are unchanged and still read OpenStreetMap and Protomaps (the source carries `Credits.html`).
- Fonts: the existing Noto Sans Regular and Medium only. Latin glyph ranges only, so a place with no English name shows
  blank boxes for its local script until WW adds fonts.
- Layering (fixed after review): the regional file also carries z0 to z5 tiles (a z1 tile is a whole hemisphere), and
  their opaque land and water fills hid skeleton borders and labels drawn below them (country names were cut at
  longitude 0). The skeleton is now in three groups: fills first (also the "underlay" the pinch probes look for),
  borders and highways above `pm`'s fills and below its roads, labels last. Where both sources have data the lines are
  drawn twice in the same colours and labels collide with each other, so nothing doubles visibly. Checked at
  `-camera 20,-90,1` and `20,0,1` (`WW-3-globe-west.png`, `WW-3-globe.png`: country labels on both sides of 0).

## iPhone check (iPhone 15 Pro, iOS 26.6.2, Release build, voice muted, Depth look in dark mode)

Same method as #245 and LB-078: `-pinchbench 1`, a scripted pinch (strokes with flings through MapLibre's own pinch
handler) from z16 over Durham. A new last pass (11 strokes, 5.5 s) zooms on to the whole globe. The 9 passes run on one
launch; the first is cold.

| Pass | Zoom end | Worst frame gap | Main-thread gap | Stalls over 250 ms | Longest blank probe |
|---|---|---|---|---|---|
| 1: Durham z16 to z8, cold | 8.4 | 29 ms | 19 ms | 0 | 0 ms |
| 7: Durham z16 to z8, warm | 8.5 | 22 ms | 17 ms | 0 | 0 ms |
| 8: Durham z16 to about z6 | 6.6 | 22 ms | 17 ms | 0 | 0 ms |
| **9: Durham z16 to the whole globe (z0.7)** | 0.7 | **34 ms** | 21 ms | **0** | **0 ms** |

(Run on the build with the layering fix. Median frame time 16.7 ms in every pass; globe pass p95 25 ms.)

- **No stall over 250 ms and no blank frame in any of the 9 passes.** The probe is "nothing but the background colour
  at 9 points of the screen", which the skeleton makes impossible (`blank_*` is 0 everywhere).
- Detail is the only thing that arrives late: the probes for the real (regional) tile saw "only the skeleton" for 1.7 s
  at most during the globe pass. That is the intended fallback, drawn at once.
- The globe pass did not report a settled map within the 10 s hold (`tiles_done_after_zoom_ms` is -1). The frame rate
  stayed at 60 fps; I did not chase it here.
- Raw JSON is in `data/ww3/device/` (not committed).

## Not covered

- Looks other than Classic and Depth were not run on the phone. All share the same `MapStyle` layers.
