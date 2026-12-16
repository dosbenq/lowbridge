#!/bin/zsh
# Install the road graph, search index, speed factors and map tiles (and terrain, if built) into the region folder
# Documents/regions/north-carolina/ of the Lowbridge app in an iOS Simulator. With --build it first builds, installs
# and allows location for the app; it always (re)launches the app at the end.
#   app/scripts/sim_data.sh [--build] [launch args...]     e.g. app/scripts/sim_data.sh --build -fps
#   env: SEARCH (search index file, default data/lb084/...), SIM (simulator name or UDID, default "iPhone 17e"), CONFIG (Release (default) or Debug), DD (DerivedData path)
# Inputs (git-ignored, under data/): lb082/north-carolina.graph (graph 1.4), lb084/north-carolina.search.sqlite (search 1.3: OSM plus Overture Maps Places, LB-084; town lines, 18 stop categories, brands), lb013/nc-z14.pmtiles.
set -euo pipefail
ROOT=${0:A:h:h:h}
BUNDLE=app.lowbridge.Lowbridge
SIM=${SIM:-iPhone 17e}
CONFIG=${CONFIG:-Release}  # Debug builds the engine at -Onone, which makes routes several times slower
DD=${DD:-$ROOT/data/lb022/DerivedData}
[[ $SIM == *-*-*-*-* ]] && DEST="id=$SIM" || DEST="name=$SIM"

xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
if [[ ${1:-} == --build ]]; then
  shift
  xcodebuild -quiet -project $ROOT/app/Lowbridge/Lowbridge.xcodeproj -scheme Lowbridge -configuration $CONFIG \
    -destination "platform=iOS Simulator,$DEST" -derivedDataPath $DD build
  xcrun simctl install "$SIM" $DD/Build/Products/$CONFIG-iphonesimulator/Lowbridge.app
  xcrun simctl privacy "$SIM" grant location $BUNDLE
fi
DOCS="$(xcrun simctl get_app_container "$SIM" $BUNDLE data 2>/dev/null)/Documents" ||
  { echo "Lowbridge is not installed in $SIM: rerun with --build"; exit 1; }
# Region layout (LB-055): Documents/regions/north-carolina/<files> + installed.json, like a downloaded region.
# Replaces the flat files of the old layout (the app would also migrate those on launch, #134).
REGION="$DOCS/regions/north-carolina"
mkdir -p "$REGION"
rm -f "$DOCS"/{nc.pmtiles,north-carolina.graph,north-carolina.search.sqlite,terrain.pmtiles,speed_factors.json}
copy() {  # clonefile on APFS (instant, no extra space), plain copy otherwise
  [[ -f $1 ]] || { echo "missing $1"; exit 1; }
  rm -f "$REGION/$2"
  cp -c "$1" "$REGION/$2" 2>/dev/null || cp "$1" "$REGION/$2"
  echo "copied ${1#$ROOT/} -> Documents/regions/north-carolina/$2"
}
copy $ROOT/data/lb082/north-carolina.graph north-carolina.graph
copy $ROOT/ml/traveltime/speed_factors.json speed_factors.json  # learned costs (LB-023, placeholder Porto fit)
copy ${SEARCH:-$ROOT/data/lb084/north-carolina.search.sqlite} north-carolina.search.sqlite  # SEARCH: alternative index file
[[ -f $REGION/nc.pmtiles ]] || copy $ROOT/data/lb013/nc-z14.pmtiles nc.pmtiles
[[ -f $REGION/terrain.pmtiles ]] || { [[ -f $ROOT/data/lb021/terrain.pmtiles ]] && copy $ROOT/data/lb021/terrain.pmtiles terrain.pmtiles || true; }
# installed.json: the region entry the list shows (sizes from disk; data_version "local" so a manifest offers an update).
python3 -I - "$REGION" <<'PY'
import json, os, sys
d = sys.argv[1]
roles = {"nc.pmtiles": "tiles", "north-carolina.graph": "graph", "north-carolina.search.sqlite": "search",
         "terrain.pmtiles": "terrain", "speed_factors.json": "speeds"}
files = [{"role": r, "name": n, "url": "", "size": os.path.getsize(os.path.join(d, n)), "sha256": ""}
         for n, r in roles.items() if os.path.exists(os.path.join(d, n))]
json.dump({"id": "north-carolina", "name": "North Carolina", "bbox": [-84.33, 33.84, -75.46, 36.59],
           "data_version": "local", "files": files}, open(os.path.join(d, "installed.json"), "w"))
PY
xcrun simctl launch --terminate-running-process "$SIM" $BUNDLE "$@"
