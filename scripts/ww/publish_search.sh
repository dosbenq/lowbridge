#!/bin/bash
# Publish the US search shards to our R2 bucket, add-only (results/nav/NAV-4.md).
#
#   scripts/ww/publish_search.sh <pack dir> <version>        e.g.  scripts/ww/publish_search.sh data/ussearch/pack us-20261217-v1
#
#   PREFIX=addresses scripts/ww/publish_search.sh <address pack dir> <version>     the address layers (scripts/ww/address_layers.py)
#
# <pack dir> is the output of `scripts/ww/us_search.py pack`: search.pmtiles, LICENSES.txt, manifest.json. They go under search/<version>/,
# manifest.json last, so a half-finished upload is not readable as a set. Every object is written with If-None-Match: * so nothing that
# exists is ever replaced; a run that was interrupted can be started again and skips the files that are already there with the same size.
# Stops before uploading anything if the bucket would end up over BUCKET_LIMIT_GB (default 30). Each file is read back through the public
# address and compared by sha256. Needs the aws CLI and data/r2.env; no value from that file is printed.
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC="${1:?pack dir}"; VERSION="${2:?version, e.g. us-20261217-v1}"
[[ "$VERSION" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "version may hold a-z 0-9 . - only"; exit 1; }
case "${PREFIX:=search}" in
  search) FILES=(search.pmtiles LICENSES.txt manifest.json);;
  addresses) FILES=(); for f in "$SRC"/*.pmtiles; do FILES+=("$(basename "$f")"); done; FILES+=(LICENSES.txt manifest.json);;
  *) echo "PREFIX is search or addresses"; exit 1;;
esac
for n in "${FILES[@]}"; do [ -s "$SRC/$n" ] || { echo "$SRC/$n is missing"; exit 1; }; done

set -a; . data/r2.env; set +a
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
api() { local op="$1"; shift; aws s3api "$op" --endpoint-url "$R2_ENDPOINT" --bucket "$R2_BUCKET" "$@"; }
prefix="$PREFIX/$VERSION"

bucket=$(api list-objects-v2 --query 'sum(Contents[].Size)' --output text | awk '{s+=$1} END {printf "%.0f", s}')
todo=(); add=0
for n in "${FILES[@]}"; do
  size=$(stat -f%z "$SRC/$n")
  have=$(api list-objects-v2 --prefix "$prefix/$n" --query "Contents[?Key=='$prefix/$n'].Size | [0]" --output text 2>/dev/null || echo None)
  if [ "$have" = "$size" ]; then echo "$prefix/$n is already there ($size bytes)"
  elif [ "$have" != "None" ] && [ -n "$have" ]; then echo "$prefix/$n exists with another size; publish under a new version"; exit 1
  else todo+=("$n"); add=$((add + size)); fi
done
awk -v b="$bucket" -v a="$add" -v l="${BUCKET_LIMIT_GB:-30}" 'BEGIN {
  printf "bucket %.2f GB, this upload %.2f GB, after %.2f GB (limit %s GB)\n", b/1e9, a/1e9, (b+a)/1e9, l; exit ((b+a)/1e9 > l) }' || { echo "over the limit, nothing uploaded"; exit 1; }
[ "${DRY_RUN:-}" ] && exit 0

for n in ${todo[@]+"${todo[@]}"}; do
  case "$n" in *.json) type=application/json;; *.txt) type="text/plain; charset=utf-8";; *) type=application/octet-stream;; esac
  AWS_MAX_ATTEMPTS=8 api put-object --key "$prefix/$n" --body "$SRC/$n" --if-none-match '*' --content-type "$type" \
    --cache-control "public, max-age=31536000, immutable" --cli-read-timeout 0 >/dev/null
  echo "uploaded $prefix/$n ($(stat -f%z "$SRC/$n") bytes)"
done
url="${R2_PUBLIC_URL%/}"
for n in "${FILES[@]}"; do
  want=$(shasum -a 256 "$SRC/$n" | cut -d' ' -f1)
  got=$(curl -sf --retry 5 --retry-all-errors "$url/$prefix/$n" | shasum -a 256 | cut -d' ' -f1)
  [ "$want" = "$got" ] && echo "  $n: sha256 $got matches through the public address" || { echo "  $n: sha256 MISMATCH"; exit 1; }
done
