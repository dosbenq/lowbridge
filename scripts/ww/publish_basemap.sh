#!/bin/bash
# WW-1: cut the US basemap (zoom 0 to 14) from a Protomaps planet build, upload it to R2 and publish world.json.
#
#   scripts/ww/publish_basemap.sh [BUILD]          BUILD is a build.protomaps.com date, default 20261215
#   STEPS="extract" scripts/ww/publish_basemap.sh  run only some of: region extract upload manifest verify
#
# Needs: pmtiles (go-pmtiles) on PATH or in $PMTILES, aws CLI, uv, and data/r2.env with R2_ACCESS_KEY_ID,
# R2_SECRET_ACCESS_KEY, R2_BUCKET, R2_ENDPOINT, R2_PUBLIC_URL. The values are never printed; this script has no `set -x`.
# The upload only adds objects under <BUILD>/ and then world.json. It never deletes anything (nc-z14.pmtiles stays).
set -euo pipefail
cd "$(dirname "$0")/../.."
BUILD="${1:-20261215}"
STEPS="${STEPS:-region extract upload manifest verify}"
PM="${PMTILES:-$(command -v pmtiles || echo data/ww0b/tools/pmtiles/pmtiles)}"
WORK="data/ww1/$BUILD"; mkdir -p "$WORK"
NE="data/ww1/ne/ne_10m_admin_0_countries.geojson"   # Natural Earth 10m countries, public domain
FILE="$WORK/us-basemap.pmtiles"
want() { [[ " $STEPS " == *" $1 "* ]]; }

set -a; . data/r2.env; set +a
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required  # R2 rejects the newer default checksums
s3() { aws s3 "$@" --endpoint-url "$R2_ENDPOINT"; }

if want region; then
  [ -f "$NE" ] || { echo "missing $NE (download ne_10m_admin_0_countries.geojson from naturalearthdata.com)"; exit 1; }
  uv run --with shapely scripts/ww/make_us_region.py "$NE" data/ww1
fi

if want extract; then
  # A region (not one bbox): Alaska crosses the antimeridian. Free disk is checked first: the file is about 8 GB.
  need_gb=12; free_gb=$(df -g . | awk 'NR==2{print $4}')
  [ "$free_gb" -ge "$need_gb" ] || { echo "only ${free_gb} GB free, need $need_gb"; exit 1; }
  start=$(date +%s)
  "$PM" extract "https://build.protomaps.com/$BUILD.pmtiles" "$FILE.part" --region=data/ww1/us-region.geojson --maxzoom=14
  mv "$FILE.part" "$FILE"
  echo $(( $(date +%s) - start )) > "$WORK/extract_seconds"
fi

if want upload; then
  # Same key as the final name; world.json is not written yet, so the half-finished upload is invisible to the app.
  s3 cp "$FILE" "s3://$R2_BUCKET/$BUILD/us-basemap.pmtiles" --no-progress
fi

if want manifest; then
  bytes=$(stat -f%z "$FILE"); sha=$(shasum -a 256 "$FILE" | cut -d' ' -f1)
  uv run --no-project python - "$BUILD" "$bytes" "$sha" "data/ww1/us-coverage.geojson" > "$WORK/world.json" <<'PY'
import json, sys
build, size, sha, cov = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
geom = json.load(open(cov))["features"][0]["geometry"]
# schema 1. Files are paths relative to the bucket root, so the public URL (r2.dev now, a custom domain later) is not baked in.
# `coverage` is where navigation and search work; an outside-coverage view is view-only (WW-19). A new country is a new entry.
print(json.dumps({"schema": 1, "version": build, "planet_build": build,
  "basemaps": [{"id": "us", "file": f"{build}/us-basemap.pmtiles", "bytes": size, "sha256": sha,
                "minzoom": 0, "maxzoom": 14, "coverage": geom}]}, separators=(",", ":")))
PY
  # world.json last, with a short Cache-Control so a new version is picked up within minutes.
  s3 cp "$WORK/world.json" "s3://$R2_BUCKET/world.json" --content-type application/json --cache-control "public, max-age=300" --no-progress
fi

if want verify; then
  url="$R2_PUBLIC_URL"; url="${url%/}"
  echo "world.json:"; curl -sf "$url/world.json" -o "$WORK/world.remote.json"; cmp "$WORK/world.json" "$WORK/world.remote.json" && echo "  matches local"
  # A 206 with the right total even when the client asks for gzip (GitHub Pages got this wrong, WW-0b).
  hdr=$(curl -s -D - -o /dev/null -H "Accept-Encoding: gzip" -H "Range: bytes=0-126" "$url/$BUILD/us-basemap.pmtiles")
  echo "$hdr" | tr -d '\r' | grep -iE '^(HTTP|content-range|content-encoding|cache-control|etag|accept-ranges)' | sed -E 's#https?://[^ ]+#<url>#g'
  bytes=$(stat -f%z "$FILE")
  echo "$hdr" | grep -qi "content-range: bytes 0-126/$bytes" && echo "  range OK: 206, total $bytes" || { echo "  range check FAILED"; exit 1; }
  remote=$(s3 ls "s3://$R2_BUCKET/$BUILD/us-basemap.pmtiles" | awk '{print $3}')
  [ "$remote" = "$bytes" ] && echo "  size matches ($bytes)" || { echo "  size mismatch: $remote vs $bytes"; exit 1; }
  # Full hash: stream the object back and compare, so the upload is proven byte for byte.
  rsha=$(curl -sf "$url/$BUILD/us-basemap.pmtiles" | shasum -a 256 | cut -d' ' -f1)
  [ "$rsha" = "$(shasum -a 256 "$FILE" | cut -d' ' -f1)" ] && echo "  sha256 matches" || { echo "  sha256 MISMATCH"; exit 1; }
fi
