#!/bin/bash
# NAV-8b: before/after screenshots of the basemap trims, on a simulator of your own (by UDID, never `booted`).
#   scripts/ww/trim_shots.sh <udid> <Lowbridge.app> <outdir>
# "before" is the map as published; "after" is `-tilemaxzoom 13`, which asks for no tile past z13 and stretches z13 tiles, the same picture
# as a basemap without its z14 level. Same camera for both. The location prompt must be answered once by hand (Don't Allow).
set -euo pipefail
SIM="${1:?udid}"; APP="${2:?app}"; OUT="${3:?outdir}"; mkdir -p "$OUT"
xcrun simctl install "$SIM" "$APP"
shot() {  # name lat lon zoom maxzoom
  xcrun simctl terminate "$SIM" app.lowbridge.Lowbridge 2>/dev/null || true
  xcrun simctl launch "$SIM" app.lowbridge.Lowbridge -camera "$2,$3,$4" -tilemaxzoom "$5" >/dev/null
  sleep 30; xcrun simctl io "$SIM" screenshot "$OUT/$1.png" >/dev/null 2>&1
}
for z in 14.5 16; do
  shot "city-durham-z$z-before" 35.9965 -78.9012 $z 14;  shot "city-durham-z$z-after" 35.9965 -78.9012 $z 13
  shot "rural-kinsley-z$z-before" 37.92 -99.41 $z 14;    shot "rural-kinsley-z$z-after" 37.92 -99.41 $z 13
done
