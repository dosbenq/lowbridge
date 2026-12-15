# Regions (downloadable map data)

**Status: v1 (LB-055).** A region is the set of files the app needs for one area: map tiles, road graph,
search index and, optionally, terrain. A **region manifest** lists the regions on offer. Hosting is out of
scope: the app only reads a manifest URL it is given, and by default none is configured (nothing downloads).

## Manifest (`manifest.json`)

```json
{
  "format": "lowbridge-regions",
  "version": 1,
  "regions": [{
    "id": "north-carolina",
    "name": "North Carolina",
    "bbox": [-84.33, 33.84, -75.46, 36.59],
    "data_version": "2026.12.15",
    "files": [
      {"role": "tiles",  "name": "nc.pmtiles", "url": "nc.pmtiles", "size": 372156626, "sha256": "<64 hex>"},
      {"role": "graph",  "name": "north-carolina.graph", "url": "north-carolina.graph", "size": 261669864, "sha256": "..."},
      {"role": "search", "name": "north-carolina.search.sqlite", "url": "north-carolina.search.sqlite", "size": 187465728, "sha256": "..."},
      {"role": "terrain", "name": "terrain.pmtiles", "url": "terrain.pmtiles", "size": 41163913, "sha256": "..."}
    ]
  }]
}
```

- `id`: plain name (no `/`, not starting with `.`); it is the folder name on the device.
- `bbox`: west, south, east, north in degrees.
- `data_version`: dotted numbers compared part by part (`2026.9` < `2026.12`, a missing part is 0). The app
  offers an update when the manifest's version is higher than the installed one.
- `files[].role`: `tiles` (PMTiles, z14, Protomaps v4), `graph` ([graph.md](graph.md)), `search`
  ([search.md](search.md)), `terrain` (optional elevation PMTiles), `speeds` (optional `speed_factors.json`, learned travel-time factors; only present in migrated or hand-installed regions today). `name` is the file name inside the region
  folder (plain name). `url` is absolute, or relative to the manifest's URL. `size` is in bytes; `sha256` is lowercase hex.
- The download size of a region is the sum of its file sizes; the installed size is the same. An update downloads
  less: files whose `sha256` is unchanged are kept (see "Updates: unchanged files are not downloaded").
- The server must support HTTP `Range` requests so interrupted downloads can resume.

Swift: `RegionManifest.decode` in `app/Regions` validates this (including the plain names) before use.

## On the device

```
Documents/regions/<id>/<files>, installed.json   installed region; installed.json = its manifest entry (+ `update`, below)
Documents/regions/.staging-<id>/                 download in progress (verified files, resume data, links to reused files)
```

A download fetches each file with a background `URLSession`, checks size and sha256, and only when every file
is verified swaps the staging folder in for `regions/<id>/` in one rename (an update replaces the old folder,
so the old version stays usable until then). Cancel or a failure keeps resume data in the staging folder.
Delete removes the folder.

The app opens the files of the active region (`activeRegion` default, set on install), else any installed
region, else the flat files in `Documents/` from before regions (`nc.pmtiles`, `north-carolina.graph`,
`north-carolina.search.sqlite`, `terrain.pmtiles`, `speed_factors.json`).

### Updates, deletes and the running app (#133)

An install, update or delete runs through `RegionReloader` (`app/Regions`): consumers close (route in progress and
navigation cleared, engine and mapped graph released; search index closed; map removed and tile handles dropped),
then the folder is swapped or removed, then the consumers reopen on the active region, or show "No map file" when none
is left. No restart. Verification of the new files (sha256) happens first, while everything is still open. Changes
run one at a time. The map opens its tiles through a symlink in Caches whose name changes with every region change,
because MapLibre keeps PMTiles headers and directories per URL for the life of the process.

### Updates: unchanged files are not downloaded (#135)

An update only fetches the files that changed. When the user taps Update (or Resume), `UpdatePlan.make(new:installed:)`
(`app/Regions`, pure) compares the new manifest entry with the installed one: a new file is **reused** when the installed
version has a file with the same `role`, the same `size` and the same non-empty `sha256` (the name may differ). Migrated
installs (#134) record no sha256 and so reuse nothing until their first update completes.

`RegionPaths.stageReusable` then, off the main actor and before anything is closed:

1. hashes the installed file and checks it against the new entry (a damaged or missing file is not reused and is downloaded);
2. **hard-links** it into the staging folder (no copy, no extra disk space; falls back to a copy if linking fails). It is
   never moved: the installed version stays complete and usable until the swap, and Cancel or Discard only removes links.

From there the normal flow applies unchanged: `next()` skips files already in staging, `verifyStaged` checks every file
again, and `RegionReloader` closes the engine, search and map, swaps the folders and reopens. The swap replaces the old
folder, which drops the old *names*; the reused inodes live on under the new ones, so a file the engine had mapped is
simply unmapped at close and mapped again at reopen (the same graph inode before and after, checked with `lsof`).

The list shows "Update: 190 MB of 862 MB" (bytes to fetch of the total) before the update, and the progress bar counts
fetched bytes only. `.download.json` carries `reused` (file names), so a relaunch or a download that finishes in the
background still knows which files were linked. After the install, `installed.json` carries what was saved, next to the
manifest entry (a manifest never has this key; older `installed.json` files simply lack it):

```json
"update": {"reused": ["nc.pmtiles", "north-carolina.graph", "terrain.pmtiles"], "reusedBytes": 695725951, "downloadedBytes": 203563008}
```

The log has `update <id>: reusing N files (...) from the installed version, fetching ... bytes` and, at the end,
`installed <id> <version>: reused N files (...), downloaded ... bytes`. The row of an installed region shows "Last update
downloaded 203.6 MB of 899.3 MB; 695.7 MB unchanged".

### Design note: binary deltas (not implemented)

Per-file skip saves whole files; a changed file is still fetched whole. Sizes measured on the consecutive builds we have
(`results/m6/I-135.md`, script `app/scripts/delta_estimate.py`; they are feature additions on the same OSM extract, so a
**best case**; a real data refresh renumbers nodes and edges and moves everything after the first change):

| Scheme | Graph m4 to m5 (282 MB) | Search m7 to m8 (204 MB) | Notes |
|---|---|---|---|
| Whole file (today) | 282 MB | 204 MB | |
| Per-section skip (graph, CRC-32 in the section table) | 282 MB (every large section changed or is new) | n/a | free to compute, but one inserted node shifts every section |
| Block dedup / SQLite page diff (4 KB) | 282 MB (99.7%) | 133 MB (65%) | pages are repacked, offsets shift |
| Compressed whole file (lzma) | 99 MB (35%) | 47 MB (23%) | no delta at all, just compression on the server |
| Long-window binary patch (lzma proxy for bsdiff / zstd --patch-from) | 36 MB (13%) | 14 MB (7%) | needs the old file on the device; best case |

Options: (1) per-section diffs of the graph: useless in practice (above); the section table's CRCs stay useful only for
skipping a section when a *format-only* change leaves one alone. (2) Tile-level diff of PMTiles by tile hash: the only
scheme that scales to the biggest file (tiles are 41% of a region and gzip-compressed already, so compression and byte
patches do nothing), and local OSM edits touch few tiles; it needs the server to publish per-tile hashes (or the PMTiles
directory) and the device to rebuild a PMTiles file from the old one plus changed tiles. Not measurable here: the two PMTiles
builds we have (z14 and full) are not consecutive. (3) Whole-file patch (bsdiff / zstd patch-from / xdelta3): 7 to 13% at
best, needs a patch library in the app (none in the system frameworks: Compression has LZMA but no patch mode), patches
generated per (from, to) version pair, and the old file at hand while the new one is built (2x disk for the largest file).

**Recommendation.** Do the cheap thing first: publish the graph and search files compressed (lzma or zstd, the sha256
in the manifest stays that of the decompressed file) for a 3 to 4x smaller download with no version pairs; the app can
decompress while writing the staging file (`COMPRESSION_LZMA` is in the system `Compression` framework). Add tile-level
diffs of PMTiles once a region's tiles are large and there are two real consecutive builds to measure; skip per-section
and per-page diffs. Use whole-file patches only if lzma-compressed downloads prove too big. This is why #135 stops at
per-file skip here.

### Downloads while the app is suspended (#132)

The background `URLSession` (`app.lowbridge.regions`) is reconnected at launch and in
`application(_:handleEventsForBackgroundURLSession:completionHandler:)`. A staging folder carries `.download.json`
(the region and manifest URL being fetched) so a file that arrives while the app was suspended or relaunched can be
verified, staged and, if it was the last one, installed with no UI. The system's completion handler is called on the
main queue after `urlSessionDidFinishEvents` and after that work (including the reload) has finished.

### Migrating flat files (#134)

At first use of the data files after launch (`RegionPaths.migrateLegacy`, rules in `LegacyMigration`):

- **No region installed and at least one flat map file present:** every flat file is *moved* (never copied) into
  `Documents/regions/north-carolina/` with an `installed.json` (name "North Carolina", `data_version` `local`,
  `url` and `sha256` empty because migrated files are not re-hashed). `local` sorts below any manifest version,
  so a manifest offering North Carolina shows "Update available". One log line: `REGIONS migrated ...`.
- **A region is installed:** a flat file whose role the installed region has is a duplicate and is deleted
  (log line `REGIONS removed ...`). A flat file whose role no installed region has is kept as the fallback.
- Crash safe: files move into `regions/.migrating-north-carolina/`, which is renamed to `regions/north-carolina/`
  as the last step; a leftover folder is completed (or deleted if a region got installed) on the next launch.
- Idempotent: once the flat files are gone, launch does nothing.

## Settings

The manifest URL is the `regionManifestURL` default: set it in the Regions screen (About, then Regions) or at
launch with `-regionManifestURL http://localhost:8000/manifest.json`. Unset: the list is empty.

## Development

```sh
python3 app/scripts/make_region_manifest.py --version 2026.12.15   # data/lb055/serve/: symlinks + manifest.json
python3 app/scripts/serve_regions.py data/lb055/serve --rate 40    # 127.0.0.1:8000, Range support, MB/s throttle
```

The iOS Simulator reaches the Mac's loopback at `localhost`. Regenerate with a higher `--version` to see
"update available".
