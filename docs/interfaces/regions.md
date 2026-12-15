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
- The download size of a region is the sum of its file sizes; the installed size is the same.
- The server must support HTTP `Range` requests so interrupted downloads can resume.

Swift: `RegionManifest.decode` in `app/Regions` validates this (including the plain names) before use.

## On the device

```
Documents/regions/<id>/<files>, installed.json   installed region; installed.json = its manifest entry
Documents/regions/.staging-<id>/                 download in progress (verified files, resume data)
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
