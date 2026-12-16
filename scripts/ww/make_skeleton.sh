#!/bin/bash
# WW-3: cut the world skeleton (zoom 0 to 6) from a Protomaps planet build into the app bundle.
#   scripts/ww/make_skeleton.sh [BUILD]    BUILD is a build.protomaps.com date, default 20261215 (use the same build as publish_basemap.sh)
# Needs pmtiles (go-pmtiles) on PATH or in $PMTILES. Falls back to z0 to 5 if the z6 file is over 100 MB (it was 45 MB).
set -euo pipefail
cd "$(dirname "$0")/../.."
BUILD="${1:-20261215}"
PM="${PMTILES:-$(command -v pmtiles || echo data/ww0b/tools/pmtiles/pmtiles)}"
OUT=app/Lowbridge/Lowbridge/MapAssets/world-z6.pmtiles
"$PM" extract "https://build.protomaps.com/$BUILD.pmtiles" "$OUT" --maxzoom=6
size=$(stat -f%z "$OUT")
echo "$OUT: $size bytes"
[ "$size" -lt 100000000 ] || { echo "over 100 MB: use --maxzoom=5 and update World.skeletonMaxZoom"; exit 1; }
