#!/bin/bash
# Screenshot review (NAV-11): one simulator (UDID in $1), locations from locations.txt (name lat lon zoom...), light and dark.
UD=$1; OUT=$2; LOC=$3; mkdir -p "$OUT"
while read -r name lat lon zooms; do
  [ -z "$name" ] && continue
  for scheme in light dark; do
    xcrun simctl ui "$UD" appearance $scheme
    for z in $zooms; do
      [ -f "$OUT/${name}_z${z}_${scheme}.png" ] && continue
      xcrun simctl terminate "$UD" app.lowbridge.Lowbridge >/dev/null 2>&1
      xcrun simctl launch "$UD" app.lowbridge.Lowbridge -camera "$lat,$lon,$z" >/dev/null
      sleep 9
      xcrun simctl io "$UD" screenshot "$OUT/${name}_z${z}_${scheme}.png" >/dev/null 2>&1
    done
  done
done < "$LOC"
