#!/bin/bash
# The watch app next to the iPhone app in a paired pair of simulators. The iPhone project never builds or embeds it (a watch app
# inside the iPhone build would need a registered Apple Watch to sign), so for the simulator it is copied into the built iPhone app.
#   app/scripts/watch_sim.sh <built Lowbridge.app for the simulator> <iPhone sim udid> <Watch sim udid> [derived data dir]
# Both simulators must be booted and paired (xcrun simctl pair <watch> <phone>). Build the iPhone app first, as usual.
set -euo pipefail
cd "$(dirname "$0")/.."
PHONE_APP=$1 PHONE=$2 WATCH=$3 DD=${4:-/tmp/lowbridge-watch-dd}
xcodebuild -project Watch/LowbridgeWatch.xcodeproj -scheme LowbridgeWatch -configuration Debug \
  -destination "platform=watchOS Simulator,id=$WATCH" -derivedDataPath "$DD" build -quiet
WATCH_APP=$DD/Build/Products/Debug-watchsimulator/LowbridgeWatch.app
STAGE=$(mktemp -d)
cp -R "$PHONE_APP" "$STAGE/Lowbridge.app"
mkdir -p "$STAGE/Lowbridge.app/Watch"
cp -R "$WATCH_APP" "$STAGE/Lowbridge.app/Watch/"
codesign --force --sign - --preserve-metadata=entitlements "$STAGE/Lowbridge.app"
xcrun simctl install "$PHONE" "$STAGE/Lowbridge.app"
xcrun simctl install "$WATCH" "$WATCH_APP"
xcrun simctl launch "$WATCH" app.lowbridge.Lowbridge.watchkitapp
rm -rf "$STAGE"
