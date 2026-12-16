# WW-1: the US basemap on R2 with a versioned manifest (#283)

The US basemap (zoom 0 to 14, 50 states and DC) is in our R2 bucket, and a small `world.json` at the bucket root tells
the app where it is. Cut, uploaded and verified end to end on 2026-12-16.

## What is in the bucket

| Object | Size | Notes |
|---|---|---|
| `20261215/us-basemap.pmtiles` | **8,060,096,638 bytes (7.51 GiB)** | Protomaps basemap v4.15.2, planet build 20261215, cut with the US region |
| `world.json` | 84,222 bytes | the manifest, written last, `Cache-Control: public, max-age=300` |
| `nc-z14.pmtiles` | 354.9 MiB | the NC test file from WW-0, untouched (keep it until WW-2 is merged) |

The estimate in the issue was 8 to 10 GB; the real file is 8.06 GB.

## Times (this Mac, home connection)

- Cut (`pmtiles extract` of the planet build over the network, 4 download threads): **158 s**. It read 8.5 GB
  (overfetch 5%) in 273 requests for 3,868,485 tile entries (5,049,266 region tiles). A dry run of the same command
  takes 42 s and prints the size, which is how the 8.1 GB estimate was known beforehand.
- Upload (`aws s3 cp`, multipart, about 960 parts of 8 MiB): about **49 minutes** (about 2.7 MB/s up).
- Check: the full read-back for the hash took under 30 minutes.

## The region

Alaska crosses the antimeridian, so one bounding box does not work. `scripts/ww/make_us_region.py` takes the
"United States of America" feature of Natural Earth 10 m countries (public domain, downloaded once to
`data/ww1/ne/`), keeps the 74 polygons of the 50 states, pads them 0.05 degrees (about 5 km, so border tiles are whole)
and simplifies to 0.005 degrees: 7,608 points, bounds lon -179.19 to 179.83 (Aleutians on both sides of 180 degrees),
lat 18.86 to 71.46 (Hawaii to Utqiagvik). `pmtiles extract --region` cut it as one MultiPolygon. Puerto Rico, Guam and
the other territories are not included.

A second, coarser copy (simplified 0.05 degrees, 1,584 points) goes into the manifest as the coverage shape that
the app reads to decide where navigation and search work (#285).

## `world.json` (schema 1)

```json
{"schema": 1, "version": "20261215", "planet_build": "20261215",
 "basemaps": [{"id": "us", "file": "20261215/us-basemap.pmtiles", "bytes": 8060096638, "sha256": "…",
               "minzoom": 0, "maxzoom": 14, "coverage": {"type": "MultiPolygon", "coordinates": ["…"]}}]}
```

- Files are paths relative to the bucket root, so the public host (r2.dev now, a custom domain later) is not baked in.
- A new country is a new `basemaps` entry with its own file and `coverage`; the app unions the coverages (#285 reads
  this file; `app/Regions` `WorldManifest` decodes exactly this shape and has a test for it).
- It is written after the data upload, so a half-finished upload is never visible. A new version goes in a new
  `<version>/` folder, so an old phone never sees a file change under a URL it already knows.

## Verification (all passed)

- `world.json` read back through the public URL is byte for byte the local copy.
- A range request with `Accept-Encoding: gzip` for bytes 0 to 126: `206`, `Content-Range: bytes 0-126/8060096638`,
  `Accept-Ranges: bytes`, no `Content-Encoding` (the GitHub Pages trap from WW-0b does not apply).
- Object size equals the local size. Full read-back through the public URL: sha256 equals the manifest's.
- The upload used `AWS_REQUEST_CHECKSUM_CALCULATION=when_required`, which R2 needs with the current aws CLI.
- Never overwrites or deletes: only `cp` of new keys, then `world.json`. `nc-z14.pmtiles` is still listed.

## Open items for Aditya

- **r2.dev is fine for Aditya's own devices.** The tile object has no `Cache-Control` header and r2.dev is
  rate-limited. Before anyone else uses the app the bucket needs a custom domain with a long `Cache-Control` on
  `<version>/*` (and a short one on `world.json`). This story does not block on it.
- The monthly refresh is `scripts/ww/publish_basemap.sh <build>`: about 3 minutes to cut and roughly 50 minutes to
  upload on this connection; it needs 12 GB of free disk for the file and removes nothing in the bucket. Old version
  folders are not deleted by the script.

## Run it

```
scripts/ww/publish_basemap.sh 20261215            # all steps
STEPS="extract" scripts/ww/publish_basemap.sh     # or any of: region extract upload manifest verify
```

It reads `data/r2.env` (git-ignored) and prints no credential, account or endpoint value.
