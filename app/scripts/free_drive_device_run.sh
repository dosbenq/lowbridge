#!/bin/bash
# LB-046: free drive's battery on the iPhone (not run yet; the simulator has no energy model, see results/m5/LB-046.md).
#
#   DEVICE=<devicectl id> [MINUTES=10] app/scripts/free_drive_device_run.sh
#       Two runs of the same drive, one after the other, each MINUTES long, with Instruments' Power Profiler attached to the
#       app: A) free drive off (`-freeDriveAuto NO`: the map and the location puck only), B) free drive on (`-freedrive YES`).
#       Each run's trace goes to data/lb046/device/<A|B>-<time>.trace; compare CPU, GPS (location) and energy there.
#
# Needs the Lowbridge app installed on the phone (it is never uninstalled: the NC data lives in its Documents), the phone
# unlocked with Auto-Lock off and Low Power Mode off, and a drive: either really drive it, or in Xcode choose a GPX under
# Product > Scheme > Edit Scheme > Run > Options > Default Location (a simulated location on a device is not the same load as
# a real GPS, so a real drive is the number that counts). Start the drive when the script says "go" and keep going for MINUTES.
# Voice stays muted (`-voiceMuted YES`). The phone is shared: the script waits while another devicectl or device xcodebuild runs.
# The device id comes from the environment only; never commit it.
set -u
cd "$(dirname "$0")/../.."
ROOT=$(pwd)
DEVICE=${DEVICE:?set DEVICE to the devicectl id of the iPhone}
MINUTES=${MINUTES:-10}
BUNDLE=app.lowbridge.Lowbridge
OUT=$ROOT/data/lb046/device
mkdir -p "$OUT"

busy() { for p in $(pgrep -x devicectl; pgrep -x xcodebuild); do ps -o args= -p "$p"; done 2>/dev/null | grep -v Simulator | grep -q .; }

run() {  # label, launch args...
  local label=$1; shift
  while busy; do echo "phone busy: waiting"; sleep 20; done
  echo "run $label: launching with $*"
  xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$BUNDLE" -- -voiceMuted YES "$@" || { echo "launch failed (locked phone?)"; return 1; }
  sleep 5
  echo "run $label: go ($MINUTES min)"
  xcrun xctrace record --device "$DEVICE" --template 'Power Profiler' --attach Lowbridge --time-limit "${MINUTES}m" \
    --output "$OUT/$label-$(date +%Y%m%d-%H%M).trace" || echo "xctrace failed: record by hand in Instruments with the Power Profiler template"
  xcrun devicectl device process terminate --device "$DEVICE" --pid "$(xcrun devicectl device info processes --device "$DEVICE" 2>/dev/null | awk '/Lowbridge.app\/Lowbridge/ {print $1; exit}')" 2>/dev/null || true
}

run A -freeDriveAuto NO
run B -freedrive YES
echo "traces in data/lb046/device/. Report CPU, location and energy impact of B over A in results/m5/LB-046.md."
