#!/bin/bash
# WW-7: publish a built cell tree to our R2 bucket, where the app's cell reader (CellSource.swift) looks for it.
#
#   scripts/ww/publish_cells.sh <cells dir> <version>        e.g.  scripts/ww/publish_cells.sh data/ww6 nc-20261215-v1
#
# Packs the tree into one PMTiles file per level (scripts/ww/pack_cells.py), uploads them and cells.json under cells/<version>/, and reads
# every file back through the public address to compare its sha256. cells.json goes last, so a half-finished upload is not readable as a set.
# It only adds objects under cells/<version>/ and refuses a version that is already there. It never deletes anything and never touches
# world.json or the basemap. Needs the aws CLI, uv, and data/r2.env (see publish_basemap.sh); no value from that file is printed (aws's own
# error text names the endpoint, so it is not shown either).
#
#   LB_PACK_DIR      where the packed files are written (default data/ww7b/publish; <version>/ inside it is emptied first)
#   LB_MAX_BUCKET_GB stop before uploading if the bucket would be larger than this afterwards (default 30)
# A run that stopped during the upload is started again with the same command: until cells.json is there, files of the same size are kept.
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC="${1:?cells dir}"; VERSION="${2:?version, e.g. nc-20261215-v1}"
[[ "$VERSION" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "version may hold a-z 0-9 . - only"; exit 1; }
OUT="${LB_PACK_DIR:-data/ww7b/publish}/$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"
uv run --with pmtiles python scripts/ww/pack_cells.py "$SRC" "$OUT"

set -a; . data/r2.env; set +a
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
s3() { aws s3 "$@" --endpoint-url "$R2_ENDPOINT" 2>/dev/null; }

objects=$(aws s3api list-objects-v2 --bucket "$R2_BUCKET" --endpoint-url "$R2_ENDPOINT" --query 'Contents[].[Key,Size]' --output text 2>/dev/null) \
  || { echo "could not list the bucket"; exit 1; }
listing=$(printf '%s\n' "$objects" | awk -F'\t' -v p="cells/$VERSION/" 'index($1, p) == 1')
printf '%s\n' "$listing" | cut -f1 | grep -qx "cells/$VERSION/cells.json" && { echo "cells/$VERSION/ already exists in the bucket; publish under a new version"; exit 1; }
size_of() { printf '%s\n' "$listing" | awk -F'\t' -v k="cells/$VERSION/$1" '$1 == k {print $2}'; }
new=0
for f in "$OUT"/*.pmtiles "$OUT/cells.json"; do
  have=$(size_of "$(basename "$f")")
  if [ -z "$have" ]; then new=$((new + $(stat -f%z "$f"))); continue; fi
  [ "$have" = "$(stat -f%z "$f")" ] || { echo "cells/$VERSION/$(basename "$f") exists with another size; publish under a new version"; exit 1; }
done
now=$(printf '%s\n' "$objects" | awk -F'\t' '{t += $2} END {printf "%.0f", t}')
awk -v a="$now" -v b="$new" -v max="${LB_MAX_BUCKET_GB:-30}" 'BEGIN {printf "bucket: %.2f GB now, %.2f GB after this upload (limit %s GB)\n", a / 1e9, (a + b) / 1e9, max; exit (a + b > max * 1e9)}' \
  || { echo "over the bucket limit; nothing uploaded"; exit 1; }
for f in "$OUT"/*.pmtiles "$OUT/cells.json"; do
  [ -z "$(size_of "$(basename "$f")")" ] || { echo "kept cells/$VERSION/$(basename "$f") (uploaded earlier)"; continue; }
  s3 cp "$f" "s3://$R2_BUCKET/cells/$VERSION/$(basename "$f")" --cache-control "public, max-age=31536000, immutable" --no-progress >/dev/null \
    || { echo "upload of cells/$VERSION/$(basename "$f") failed"; exit 1; }
  echo "uploaded cells/$VERSION/$(basename "$f") ($(stat -f%z "$f") bytes)"
done
url="${R2_PUBLIC_URL%/}"
for f in "$OUT"/*.pmtiles "$OUT/cells.json"; do
  name=$(basename "$f")
  want=$(shasum -a 256 "$f" | cut -d' ' -f1)
  got=$(curl -sf "$url/cells/$VERSION/$name" | shasum -a 256 | cut -d' ' -f1)
  [ "$want" = "$got" ] && echo "  $name: sha256 matches through the public address" || { echo "  $name: sha256 MISMATCH"; exit 1; }
done
