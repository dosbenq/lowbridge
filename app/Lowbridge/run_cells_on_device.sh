#!/bin/bash
# WW-7: build Lowbridge (Release), install it on a connected iPhone over the existing app, copy the cells of three trips into the app's
# Documents, run the cell routing measuring mode (CellBench.swift), fetch ww7-cell-bench.json, and remove the copied cells again.
#
#   app/Lowbridge/run_cells_on_device.sh <cells dir> <cell list file> [config]
#     <cells dir>   the builder's output (data/ww6: cells.json and local/, mid/, hw/)
#     <cell list>   one `level/x/y` per line: the cells the three trips load (scripts/ww/cell_list.sh makes it with lowbridge-cells)
#     [config]      corridor config, default auto,end4,pop30
#   SOURCE=net app/Lowbridge/run_cells_on_device.sh
#     reads the published cells from the R2 bucket instead (CellSource.swift): nothing is copied, and each trip runs cold (cache emptied),
#     from the disk cache and warm. The second argument and the cell list are not needed; a config can be given as CONFIG=...
# Env: CELL_TRIP (0, 1 or 2: run only that trip, so its memory peak is its own), DEVELOPMENT_TEAM (your Apple team id, command line only), DEVICE (name or UDID), OUT (default data/ww7/device), WAIT_MIN (default 15).
# The phone must be connected by cable, unlocked, trusted, Developer Mode on. The app is installed OVER the existing one (never uninstalled), so the
# NC map and settings stay; the cells go in Documents/cells-bench and are deleted at the end. Voice is muted by launch argument only.
set -euo pipefail
cd "$(dirname "$0")/../.."
SOURCE=${SOURCE:-files}
if [ "$SOURCE" = net ]; then CONFIG=${CONFIG:-auto,end4,pop30}; NET_ARGS=(-cellSource net)
else CELLS=${1:?cells dir}; LIST=${2:?cell list}; CONFIG=${3:-auto,end4,pop30}; NET_ARGS=(-cellSource files); fi
BUNDLE=app.lowbridge.Lowbridge
OUT=${OUT:-data/ww7/device}
WAIT_MIN=${WAIT_MIN:-15}
mkdir -p "$OUT"
DEV=${DEVICE:-}
if [ -z "$DEV" ]; then
  J=$(mktemp); xcrun devicectl list devices --json-output "$J" >/dev/null 2>&1 || true
  DEV=$(python3 - "$J" <<'PY'
import json, sys
ds = json.load(open(sys.argv[1]))["result"]["devices"]
ok = [d for d in ds if d.get("hardwareProperties", {}).get("reality") != "simulated" and d.get("hardwareProperties", {}).get("platform") == "iOS"]
print(ok[0]["identifier"] if len(ok) == 1 else "")
PY
)
  rm -f "$J"
fi
[ -n "$DEV" ] || { echo "no single physical iPhone found (set DEVICE=<name or UDID>)" >&2; exit 2; }

ARGS=(-project app/Lowbridge/Lowbridge.xcodeproj -scheme Lowbridge -configuration Release -destination "id=$DEV" -derivedDataPath "$OUT/build")
[ -n "${DEVELOPMENT_TEAM:-}" ] && ARGS+=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
[ "${ALLOW_PROVISIONING:-}" = 1 ] && ARGS+=(-allowProvisioningUpdates)
xcodebuild "${ARGS[@]}" build | tail -n 3
xcrun devicectl device install app --device "$DEV" "$OUT/build/Build/Products/Release-iphoneos/Lowbridge.app"

# the cells: cells.json and the files the trips load (xz, as the bucket serves them)
if [ "$SOURCE" != net ]; then
STAGE=$(mktemp -d)
cp "$CELLS/cells.json" "$STAGE/"
while read -r key; do mkdir -p "$STAGE/$(dirname "$key")"; cp "$CELLS/$key.cell.xz" "$STAGE/$key.cell.xz"; done < "$LIST"
echo "copying $(du -sh "$STAGE" | cut -f1) of cells to the phone"
xcrun devicectl device copy to --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
  --source "$STAGE" --destination Documents/cells-bench >/dev/null
rm -rf "$STAGE"
fi

xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUNDLE" -- -cellBench YES "${NET_ARGS[@]}" -cellConfig "$CONFIG" ${CELL_TRIP:+-cellTrip $CELL_TRIP} -voiceMuted YES
JSON="$OUT/ww7-cell-bench.json"
for _ in $(seq $((WAIT_MIN * 4))); do
  sleep 15
  rm -f "$JSON"
  if xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
      --source Documents/ww7-cell-bench.json --destination "$JSON" >/dev/null 2>&1 && grep -q '"finished" : true' "$JSON"; then break; fi
done
xcrun devicectl device process terminate --device "$DEV" --pid "$(xcrun devicectl device info processes --device "$DEV" 2>/dev/null | awk '/Lowbridge/ {print $1; exit}')" >/dev/null 2>&1 || true
# remove what was copied (the app has no delete command; an empty folder is left)
xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUNDLE" -- -cellBenchCleanup YES -voiceMuted YES >/dev/null 2>&1 || true
[ -f "$JSON" ] || { echo "no ww7-cell-bench.json fetched" >&2; exit 3; }
python3 - "$JSON" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
print(r.get("model"), r.get("system"), "config", r.get("config"), "finished", r.get("finished"), r.get("error", ""))
print(f"{'trip':42} {'pass':5} {'cells':>5} {'MB':>6} {'net MB':>6} {'index':>6} {'fetch':>6} {'decode':>6} {'join':>6} {'route':>6} {'total':>6} {'peak MB':>8}")
for t in r.get("trips", []):
    print(f"{t['trip'][:42]:42} {t['pass']:5} {t.get('local_cells', 0) + t.get('hw_cells', 0):5} {t.get('fetched_mb', 0):6.1f} {t.get('network_mb', 0):6.1f} {t.get('index_s', 0):6.2f} {t.get('read_s', 0):6.2f} "
          f"{t.get('decode_s', 0):6.2f} {t.get('join_s', 0):6.2f} {t.get('route_s', 0):6.2f} {t.get('total_s', 0):6.2f} {t.get('peak_footprint_mb', 0):8.0f}  {t.get('error', '')}")
PY
