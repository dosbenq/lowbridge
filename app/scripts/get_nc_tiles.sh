#!/bin/zsh
# Fetch the pmtiles CLI, cut North Carolina out of a Protomaps daily build (default: zoom 0-14,
# about 372 MB), and (with --sim) build, install and launch the app in an iOS Simulator with the file in Documents.
#   app/scripts/get_nc_tiles.sh [--sim]
#   env: MAXZOOM (default 14; 15 gives the 798 MB file as data/lb013/nc-z15.pmtiles), BUILD (e.g. 20261214),
#        SIM (default "iPhone 18 Pro"; the simulator name or UDID), DD (DerivedData path)
# The output is data/lb013/nc-z<MAXZOOM>.pmtiles; the app always reads it as nc.pmtiles in Documents.
set -euo pipefail
ROOT=${0:A:h:h:h}
OUT=$ROOT/data/lb013
CLI=$OUT/bin/pmtiles
VER=1.31.2
ZIP=go-pmtiles-${VER}_Darwin_arm64.zip
SHA=40528f7f616fcbf91207cd48c8fc023d213f6d86c0cbf1f748732803d1880f3d  # GitHub asset digest of $ZIP
BBOX=-84.33,33.84,-75.45,36.59
BUNDLE=app.lowbridge.Lowbridge
MAXZOOM=${MAXZOOM:-14}
SRC=$OUT/nc-z$MAXZOOM.pmtiles
mkdir -p $OUT/bin

if [[ ! -x $CLI ]]; then
  tmp=$(mktemp -d)
  curl -fsSL -o $tmp/$ZIP https://github.com/protomaps/go-pmtiles/releases/download/v$VER/$ZIP
  echo "$SHA  $tmp/$ZIP" | shasum -a 256 -c -
  unzip -q -o $tmp/$ZIP pmtiles -d $OUT/bin && rm -rf $tmp
fi

if [[ ! -f $SRC ]]; then
  BUILD=${BUILD:-$(curl -fsS https://build-metadata.protomaps.dev/builds.json |
    python3 -I -c 'import json,sys; print(json.load(sys.stdin)[-1]["key"].removesuffix(".pmtiles"))')}
  echo "Extracting NC from Protomaps build $BUILD (maxzoom $MAXZOOM) to $SRC"
  $CLI extract https://build.protomaps.com/$BUILD.pmtiles $SRC --bbox=$BBOX --maxzoom=$MAXZOOM
fi
ls -lh $SRC

if [[ ${1:-} == --sim ]]; then
  SIM=${SIM:-iPhone 18 Pro}  # name or UDID; "booted" is ambiguous when several simulators run
  DD=${DD:-$OUT/DerivedData}
  xcrun simctl boot "$SIM" 2>/dev/null || true
  xcrun simctl bootstatus "$SIM" -b >/dev/null
  xcodebuild -quiet -project $ROOT/app/Lowbridge/Lowbridge.xcodeproj -scheme Lowbridge \
    -destination "platform=iOS Simulator,name=$SIM" -derivedDataPath $DD build
  xcrun simctl install "$SIM" $DD/Build/Products/Debug-iphonesimulator/Lowbridge.app
  cp $SRC "$(xcrun simctl get_app_container "$SIM" $BUNDLE data)/Documents/nc.pmtiles"
  xcrun simctl launch --terminate-running-process "$SIM" $BUNDLE
fi
