#!/bin/zsh
# Plays a GPX track as the simulated location (15 m/s, one fix a second). Stop with `xcrun simctl location <SIM> clear`.
#   app/scripts/play_drive.sh [gpx]      env: SIM (name or UDID, default "iPhone 17e")
set -euo pipefail
GPX=${1:-${0:A:h}/durham-drive.gpx}
grep -o 'lat="[^"]*" lon="[^"]*"' $GPX | sed -E 's/lat="([^"]*)" lon="([^"]*)"/\1,\2/' |
  xcrun simctl location "${SIM:-iPhone 17e}" start --speed=15 --interval=1 -
