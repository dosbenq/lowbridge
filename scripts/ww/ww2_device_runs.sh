#!/bin/bash
# WW-2 (#284): unattended iPhone runs of the streaming gate (-streambench, StreamBench.swift) on the real tile path:
# tile reader, disk cache, R2. Each run is a fresh launch at Durham z14, then a fast pan and a pinch z16 to z8.
#
#   DEVICE=<devicectl id> DEVELOPMENT_TEAM=<team> scripts/ww/ww2_device_runs.sh          build, install over the app, then
#       3 cold runs (-clearcache 1), 3 warm runs and 1 saved-area run, on whatever network the phone is on
#   DEVICE=<devicectl id> scripts/ww/ww2_device_runs.sh --cellular                      Wi-Fi off on the phone first: 3 cold, 3 warm
# Cold: the on-phone cache is emptied first. Warm: the cache holds Durham from the run before. Saved area: the installed NC region
# answers (no -nosaved). Never uninstalls the app (the NC data lives in its Documents). Raw JSON goes to data/ww2/device/ (git-ignored).
# Device and team ids come from the environment only; never commit them.
set -u
cd "$(dirname "$0")/../.."
ROOT=$(pwd); OUT=$ROOT/data/ww2/device; mkdir -p "$OUT"
BUNDLE=app.lowbridge.Lowbridge
DEVICE=${DEVICE:?set DEVICE to the devicectl id of the iPhone}
DD=$ROOT/data/ww2/DerivedData-device
APP=$DD/Build/Products/Release-iphoneos/Lowbridge.app
SHA=$(git rev-parse --short HEAD); STAMP=$(date +%Y%m%d-%H%M); MODE=${1:-wifi}
log() { echo "$(date '+%H:%M:%S') $*" | tee -a "$OUT/run.log"; }
busy() { pgrep -x devicectl >/dev/null || pgrep -x xcodebuild >/dev/null; }

if [ "$MODE" != --cellular ]; then
  log "building for the device ($SHA)"
  xcodebuild -quiet -project app/Lowbridge/Lowbridge.xcodeproj -scheme Lowbridge -configuration Release -destination generic/platform=iOS \
    -derivedDataPath "$DD" -allowProvisioningUpdates ${DEVELOPMENT_TEAM:+DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM"} build >"$OUT/build.txt" 2>&1 || { log "build failed"; grep error: "$OUT/build.txt" | head; exit 1; }
  xcrun devicectl device install app --device "$DEVICE" "$APP" >>"$OUT/run.log" 2>&1 || { log "install failed"; exit 1; }
fi

run() {  # run <label> <extra args...>
  local label=$1; shift
  while busy; do sleep 20; done
  xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$BUNDLE" -- -voiceMuted YES "$@" -streambench 1 \
    -ww0label "$label" -ww0sha "$SHA" -camera 35.9940,-78.8986,14 >>"$OUT/run.log" 2>&1 || { log "launch failed for $label"; return 1; }
  for _ in $(seq 1 48); do
    sleep 10
    if xcrun devicectl device info files --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" --subdirectory Documents/bench 2>/dev/null | grep -q "ww0-$label.json"; then
      sleep 2
      xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source "Documents/bench/ww0-$label.json" --destination "$OUT/ww0-$label.json" >/dev/null 2>&1 && { log "ok $label"; return 0; }
    fi
  done
  log "no result for $label"; return 1
}

if [ "$MODE" = --cellular ]; then
  for i in 1 2 3; do run "cellular-cold-$i-$STAMP" -nosaved 1 -clearcache 1; run "cellular-warm-$i-$STAMP" -nosaved 1; done
else
  for i in 1 2 3; do run "wifi-cold-$i-$STAMP" -nosaved 1 -clearcache 1; run "wifi-warm-$i-$STAMP" -nosaved 1; done
  run "saved-$STAMP"
fi
