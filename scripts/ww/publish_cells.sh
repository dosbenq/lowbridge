#!/bin/bash
# WW-7: publish a built cell tree to our R2 bucket, where the app's cell reader (CellSource.swift) looks for it.
#
#   scripts/ww/publish_cells.sh <cells dir> <version>        e.g.  scripts/ww/publish_cells.sh data/ww6 nc-20261215-v1
#
# Packs the tree into one PMTiles file per level (scripts/ww/pack_cells.py), uploads them and cells.json under cells/<version>/, and reads
# every file back through the public address to compare its sha256. cells.json goes last, so a half-finished upload is not readable as a set.
# It only adds objects under cells/<version>/ and refuses a version that is already there. It never deletes anything and never touches
# world.json or the basemap. Needs the aws CLI, uv, and data/r2.env (see publish_basemap.sh); no value from that file is printed.
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC="${1:?cells dir}"; VERSION="${2:?version, e.g. nc-20261215-v1}"
[[ "$VERSION" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "version may hold a-z 0-9 . - only"; exit 1; }
OUT="data/ww7b/publish/$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"
uv run --with pmtiles python scripts/ww/pack_cells.py "$SRC" "$OUT"

set -a; . data/r2.env; set +a
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
s3() { aws s3 "$@" --endpoint-url "$R2_ENDPOINT"; }

listing=$(s3 ls "s3://$R2_BUCKET/cells/$VERSION/" || true)
[ -z "$listing" ] || { echo "cells/$VERSION/ already exists in the bucket; publish under a new version"; exit 1; }
for f in "$OUT"/*.pmtiles "$OUT/cells.json"; do
  s3 cp "$f" "s3://$R2_BUCKET/cells/$VERSION/$(basename "$f")" --cache-control "public, max-age=31536000, immutable" --no-progress >/dev/null
  echo "uploaded cells/$VERSION/$(basename "$f") ($(stat -f%z "$f") bytes)"
done
url="${R2_PUBLIC_URL%/}"
for f in "$OUT"/*.pmtiles "$OUT/cells.json"; do
  name=$(basename "$f")
  want=$(shasum -a 256 "$f" | cut -d' ' -f1)
  got=$(curl -sf "$url/cells/$VERSION/$name" | shasum -a 256 | cut -d' ' -f1)
  [ "$want" = "$got" ] && echo "  $name: sha256 matches through the public address" || { echo "  $name: sha256 MISMATCH"; exit 1; }
done
