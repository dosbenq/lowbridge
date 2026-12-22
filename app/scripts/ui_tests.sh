#!/bin/zsh
# Run the app's UI tests (US-44) on an iOS Simulator: one command.
#   app/scripts/ui_tests.sh [-only-testing:LowbridgeUITests/CoreFlowTests/testOpenMap ...]    (extra args go to xcodebuild)
#   env: SIM  simulator UDID or name to use (default: create "Lowbridge UI tests" on the newest iOS runtime and delete it at the end)
#        DD   DerivedData folder (default: a folder under $TMPDIR, so the repo and data/ stay clean)
#        OUT  where the .xcresult goes (default: $TMPDIR/lowbridge-ui-tests.xcresult)
# What it does: builds the fixture (Durham graph + 599-place search index, app/Lowbridge/UITests/Fixture, git-ignored), boots the
# simulator, sets its location to the start of the test drive and allows location for the app, then runs the LowbridgeUITests scheme.
# The tests launch the app with a dead local port as map and cell server, so nothing uses the network, and with the voice muted.
# Needs: Xcode with an iOS Simulator runtime, python3. Takes about 5-8 minutes (a cold build is most of it; three tests drive a route).
set -euo pipefail
ROOT=${0:A:h:h:h}
BUNDLE=app.lowbridge.Lowbridge
TMP=${TMPDIR:-/tmp}
DD=${DD:-$TMP/lowbridge-ui-tests-dd}
OUT=${OUT:-$TMP/lowbridge-ui-tests.xcresult}
START_LAT=36.004622 START_LON=-78.919453   # the start of the drive in UITests (inside the Durham fixture graph)

python3 -I $ROOT/app/Lowbridge/UITests/make_fixture.py $ROOT/app/Lowbridge/UITests/Fixture

CREATED=""
if [[ -z ${SIM:-} ]]; then
  RUNTIME=$(xcrun simctl list runtimes available -j | python3 -I -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS") and x["isAvailable"]]; print(sorted(r,key=lambda x:[int(p) for p in x["version"].split(".")])[-1]["identifier"])')
  TYPE=$(xcrun simctl list devicetypes -j | python3 -I -c 'import json,sys; t=[x["identifier"] for x in json.load(sys.stdin)["devicetypes"] if x["name"]=="iPhone 17"]; print(t[0] if t else "com.apple.CoreSimulator.SimDeviceType.iPhone-17")')
  SIM=$(xcrun simctl create "Lowbridge UI tests" $TYPE $RUNTIME)
  CREATED=$SIM
fi
cleanup() { [[ -n $CREATED ]] && { xcrun simctl shutdown $CREATED 2>/dev/null || true; xcrun simctl delete $CREATED 2>/dev/null || true; } }
trap cleanup EXIT

xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
rm -rf "$OUT"
[[ $SIM == *-*-*-*-* ]] && DEST="id=$SIM" || DEST="name=$SIM"
cd $ROOT/app/Lowbridge
# Build first and install the app, so the location permission can be granted to an installed app (a grant before the first install is lost).
xcodebuild build-for-testing -quiet -project Lowbridge.xcodeproj -scheme LowbridgeUITests -destination "platform=iOS Simulator,$DEST" -derivedDataPath "$DD"
xcrun simctl install "$SIM" "$(echo $DD/Build/Products/Debug-iphonesimulator/Lowbridge.app)"
xcrun simctl privacy "$SIM" grant location $BUNDLE
xcrun simctl location "$SIM" set $START_LAT,$START_LON
xcodebuild test-without-building -project Lowbridge.xcodeproj -scheme LowbridgeUITests -destination "platform=iOS Simulator,$DEST" \
  -derivedDataPath "$DD" -resultBundlePath "$OUT" "$@"
echo "result bundle: $OUT"
