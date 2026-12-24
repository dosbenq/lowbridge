#!/bin/bash
# Publish a built walking set to our R2 bucket, where the app (WalkSession.swift) looks for it.
#
#   scripts/walk/publish_walk.sh <walk.pmtiles> <version>      e.g.  scripts/walk/publish_walk.sh data/walk/pack/walk.pmtiles us-20261224-v1
#
# Uploads the one file as walk/<version>/walk.pmtiles and reads it back through the public address to compare its sha256. It only
# adds that object and refuses a version that is already there; it never deletes anything and never touches the other data.
# Needs the aws CLI and data/r2.env (see scripts/ww/publish_basemap.sh); no value from that file is printed.
#
#   LB_MAX_BUCKET_GB stop before uploading if the bucket would be larger than this afterwards (default 30)
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC="${1:?walk.pmtiles}"; VERSION="${2:?version, e.g. us-20261224-v1}"
[[ "$VERSION" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "version may hold a-z 0-9 . - only"; exit 1; }
[ -s "$SRC" ] || { echo "no file at $SRC"; exit 1; }
KEY="walk/$VERSION/walk.pmtiles"

set -a; . data/r2.env; set +a
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required

objects=$(aws s3api list-objects-v2 --bucket "$R2_BUCKET" --endpoint-url "$R2_ENDPOINT" --query 'Contents[].[Key,Size]' --output text 2>/dev/null) \
  || { echo "could not list the bucket"; exit 1; }
printf '%s\n' "$objects" | cut -f1 | grep -qx "$KEY" && { echo "$KEY already exists in the bucket; publish under a new version"; exit 1; }
now=$(printf '%s\n' "$objects" | awk -F'\t' '{t += $2} END {printf "%.0f", t}')
size=$(wc -c < "$SRC" | tr -d ' ')
awk -v a="$now" -v b="$size" -v max="${LB_MAX_BUCKET_GB:-30}" 'BEGIN {printf "bucket: %.2f GB now, %.2f GB after this upload (limit %s GB)\n", a / 1e9, (a + b) / 1e9, max; exit (a + b > max * 1e9)}' \
  || { echo "over the bucket limit; nothing uploaded"; exit 1; }
aws s3 cp "$SRC" "s3://$R2_BUCKET/$KEY" --endpoint-url "$R2_ENDPOINT" --cache-control "public, max-age=31536000, immutable" --no-progress >/dev/null 2>&1 \
  || { echo "upload of $KEY failed"; exit 1; }
echo "uploaded $KEY ($size bytes)"
want=$(shasum -a 256 "$SRC" | cut -d' ' -f1)
got=$(curl -sf "${R2_PUBLIC_URL%/}/$KEY" | shasum -a 256 | cut -d' ' -f1)
[ "$want" = "$got" ] && echo "sha256 matches through the public address" || { echo "sha256 MISMATCH"; exit 1; }
