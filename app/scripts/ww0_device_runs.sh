#!/bin/bash
# WW-0 (#245): unattended iPhone runs of the map streaming gate (-streambench, StreamBench.swift).
#
#   DEVICE=<devicectl id> DEVELOPMENT_TEAM=<team> app/scripts/ww0_device_runs.sh
#       build once, install over the existing Lowbridge app (never uninstalls: the NC data lives in its Documents),
#       then 3 local-file and 3 streamed runs, interleaved, on whatever network the phone is on (Wi-Fi).
#   DEVICE=<devicectl id> app/scripts/ww0_device_runs.sh --cellular
#       Wi-Fi off on the phone first: 3 streamed runs over cellular with the build already made (reinstalled only if
#       another build replaced it). A run is kept only if the app saw a cellular path.
#   app/scripts/ww0_device_runs.sh --summary      only rewrite data/ww0/device/summary.md
#   STREAM_URL=<https url> ... --stream-only      (WW-0b) build, install, then 3 streamed runs from that URL on the
#       current network (Wi-Fi); with --cellular the 3 streamed runs use the URL too. Results go to
#       data/ww0b/device (OUT_DIR overrides) with labels prefixed "pages-" (LABEL_PREFIX overrides).
<<<<<<< HEAD
#
#   (WW-0c) STREAM_CACHE=YES|NO passes -streamcache (the WW-18 tile cache; default on when streaming), RUNS=<n> runs per series,
#       DD_DIR=<dir> a build dir of its own. R2 runs: LABEL_PREFIX=r2- (or r2cache-) OUT_DIR=data/ww0c/device.
=======
>>>>>>> origin/main
#
# Each run: `devicectl device process launch --terminate-existing` with -voiceMuted YES -streambench 1, Durham z14,
# waits for Documents/bench/ww0-<label>.json, copies it to data/ww0/device/ and checks its label, build and network.
# The phone is shared with other agents: before each launch it waits (bounded) while another devicectl or device
# xcodebuild runs, or while a Lowbridge or ParserSpike process it did not start is younger than 4 minutes.
# Locked phone: one retry after 60 s, then the run is skipped and logged. Log: data/ww0/device/run.log.
# Device and team ids come from the environment only; never commit them.
set -u
cd "$(dirname "$0")/../.."
ROOT=$(pwd)
OUT=${OUT_DIR:-$ROOT/data/ww0/device}
STREAM_URL=${STREAM_URL:-}
LABEL_PREFIX=${LABEL_PREFIX:-${STREAM_URL:+pages-}}
[ -n "$STREAM_URL" ] && [ -z "${OUT_DIR:-}" ] && OUT=$ROOT/data/ww0b/device
LOG=$OUT/run.log
BUNDLE=app.lowbridge.Lowbridge
DD=$ROOT/data/ww0/DerivedData-device
[ -n "$STREAM_URL" ] && DD=$ROOT/data/ww0b/DerivedData-device
<<<<<<< HEAD
DD=${DD_DIR:-$DD}  # DD_DIR: own build dir (WW-0c, so a parallel story's build is never reused)
=======
>>>>>>> origin/main
APP=$DD/Build/Products/Release-iphoneos/Lowbridge.app
SHA=$(git rev-parse --short HEAD)
STAMP=$(date +%Y%m%d-%H%M)
MODE=${1:-wifi}
mkdir -p "$OUT"
exec >>"$LOG" 2>&1
log() { echo "$(date '+%H:%M:%S') $*"; }
summary() { python3 -I "$ROOT/app/scripts/ww0_summary.py" "$OUT" && log "summary: $OUT/summary.md"; }
[ "$MODE" = --summary ] && { summary; exit 0; }
DEVICE=${DEVICE:?set DEVICE to the devicectl id of the iPhone}
caffeinate -i -w $$ &
TMP=$(mktemp -d)
MINE=""  # pids of processes this script launched on the phone
SEEN=""  # pid:epoch when this script first saw a foreign app process

# Bounded wait while someone else is using the phone.
wait_idle() {
  local waited=0
  while :; do
    local busy
    # only the real tools (not shells whose command text mentions them); simulator builds do not use the phone
    busy=$(for p in $(pgrep -x devicectl; pgrep -x xcodebuild); do ps -o pid=,args= -p "$p"; done 2>/dev/null | grep -v "Simulator" || true)
    local procs
    procs=$(xcrun devicectl device info processes --device "$DEVICE" 2>/dev/null | grep -E "Lowbridge.app/Lowbridge|ParserSpike.app/ParserSpike" | awk '{print $1}')
    local foreign=""
    for p in $procs; do case " $MINE " in *" $p "*) ;; *) foreign="$foreign $p";; esac; done
    # a foreign app process counts as busy for 4 minutes after this script first saw it
    local young=""
    for p in $foreign; do
      local first
      first=$(echo "$SEEN" | tr ' ' '\n' | grep "^$p:" | cut -d: -f2)
      [ -z "$first" ] && { first=$(date +%s); SEEN="$SEEN $p:$first"; }
      [ $(($(date +%s) - first)) -lt 240 ] && young="$young $p"
    done
    [ -z "$busy" ] && [ -z "$young" ] && return 0
    if [ $waited -ge 1200 ]; then log "still busy after 20 min, going ahead (${busy:+tools busy}${young:+ app pids$young})"; return 0; fi
    [ $((waited % 120)) -eq 0 ] && log "phone busy (${busy:+tools: $(echo "$busy" | awk '{print $2}' | xargs | cut -c1-80)}${young:+ app pids$young}), waiting"
    sleep 15; waited=$((waited + 15))
  done
}

install_app() {
  wait_idle
  log "installing over the existing app"
  xcrun devicectl device install app --device "$DEVICE" "$APP" >"$TMP/install.txt" 2>&1 || { log "install failed: $(tail -3 "$TMP/install.txt")"; return 1; }
}

# launch <label> <stream YES|NO>; 0 launched, 2 locked, 1 other failure
launch() {
  wait_idle
  xcrun devicectl device process launch --device "$DEVICE" --terminate-existing --json-output "$TMP/launch.json" "$BUNDLE" -- \
<<<<<<< HEAD
    -voiceMuted YES -streambench 1 -streamtiles "$2" -ww0label "$1" -ww0sha "$SHA" -camera 35.9940,-78.8986,14 ${STREAM_URL:+-streamurl "$STREAM_URL"} ${STREAM_CACHE:+-streamcache "$STREAM_CACHE"} \
=======
    -voiceMuted YES -streambench 1 -streamtiles "$2" -ww0label "$1" -ww0sha "$SHA" -camera 35.9940,-78.8986,14 ${STREAM_URL:+-streamurl "$STREAM_URL"} \
>>>>>>> origin/main
    >"$TMP/launch.txt" 2>&1
  local rc=$?
  if [ $rc -ne 0 ]; then
    grep -qi "lock" "$TMP/launch.txt" && return 2
    log "launch failed: $(tail -2 "$TMP/launch.txt" | tr '\n' ' ' | cut -c1-200)"; return 1
  fi
  local pid
  pid=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"]["process"]["processIdentifier"])' "$TMP/launch.json" 2>/dev/null)
  MINE="$MINE $pid"
  return 0
}

# fetch <label>: wait up to 4 min for the JSON, copy it back
fetch() {
  local f="ww0-$1.json" t=0
  while [ $t -lt 240 ]; do
    sleep 10; t=$((t + 10))
    if xcrun devicectl device info files --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
         --subdirectory Documents/bench 2>/dev/null | grep -q "$f"; then
      sleep 2
      xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source "Documents/bench/$f" --destination "$OUT/$f" >/dev/null 2>&1 && return 0
    fi
  done
  return 1
}

# check <label> <stream true|false> <network or "">
check() {
  python3 -I - "$OUT/ww0-$1.json" "$1" "$SHA" "$2" "$3" <<'PY'
import json, sys
p, label, sha, stream, net = sys.argv[1:]
d = json.load(open(p))
bad = []
if d.get("label") != label: bad.append("label %r" % d.get("label"))
if d.get("sha") != sha: bad.append("build %r" % d.get("sha"))
if str(d.get("stream")).lower() != stream: bad.append("stream %r" % d.get("stream"))
if net and d.get("network") != net: bad.append("network %r, wanted %s" % (d.get("network"), net))
t = d.get("total", {})
if stream == "true" and t.get("status_200"): bad.append("%d full-file 200 responses (range lost)" % t["status_200"])
print("; ".join(bad))
sys.exit(1 if bad else 0)
PY
}

# run <label> <YES|NO> <network or "">
run() {
  local label=$1 stream=$2 net=$3 want=false attempt
  [ "$stream" = YES ] && want=true
  for attempt in 1 2; do
    log "run $label (stream $stream) attempt $attempt"
    launch "$label" "$stream"; local rc=$?
    if [ $rc -eq 2 ]; then
      [ $attempt -eq 1 ] && { log "phone locked; retrying in 60 s"; sleep 60; continue; }
      log "SKIPPED $label: phone still locked"; return 1
    fi
    if [ $rc -ne 0 ]; then [ $attempt -eq 1 ] && { install_app; continue; }; log "SKIPPED $label: launch failed"; return 1; fi
    if ! fetch "$label"; then
      log "no ww0-$label.json after 4 min (another build installed?)"
      [ $attempt -eq 1 ] && { install_app; continue; }
      log "SKIPPED $label: no result"; return 1
    fi
    local why
    if why=$(check "$label" "$want" "$net"); then
      log "ok $label: $(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); c=d["cold_start"]; p=d.get("pinch_durham_z16_z8",{}); q=d.get("pan_raleigh_durham_z13",{}); print("network %s, cold %.2f s, pan worst %.0f ms drawn +%.2f s, pinch worst %.0f ms drawn +%.2f s, %.1f MB" % (d["network"], c["launch_to_drawn_s"], q.get("worst_stall_ms",-1), q.get("drawn_after_gesture_s",-1), p.get("worst_stall_ms",-1), p.get("drawn_after_gesture_s",-1), d["total"]["bytes"]/1e6))' "$OUT/ww0-$label.json")"
      return 0
    fi
    log "rejected $label: $why"
    mv "$OUT/ww0-$label.json" "$OUT/rejected-ww0-$label.json"
    if [ $attempt -eq 1 ]; then
      case "$why" in *build*|*label*|*stream*) install_app;; *network*) log "SKIPPED $label: wrong network"; return 1;; esac
      label="$label-r"
    fi
  done
  log "SKIPPED $1"; return 1
}

log "=== WW-0 device runs, mode $MODE, build $SHA ==="
if [ "$MODE" = --cellular ]; then
  [ -d "$APP" ] || { log "no device build at data/ww0/DerivedData-device; run without --cellular first"; exit 1; }
<<<<<<< HEAD
  for i in $(seq 1 "${RUNS:-3}"); do run "${LABEL_PREFIX}cellular-$i-$STAMP" YES cellular; done
=======
  for i in 1 2 3; do run "${LABEL_PREFIX}cellular-$i-$STAMP" YES cellular; done
>>>>>>> origin/main
else
  wait_idle
  log "building for the device"
  xcodebuild -quiet -project app/Lowbridge/Lowbridge.xcodeproj -scheme Lowbridge -configuration Release \
    -destination generic/platform=iOS -derivedDataPath "$DD" -allowProvisioningUpdates \
    ${DEVELOPMENT_TEAM:+DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM"} build >"$TMP/build.txt" 2>&1 \
    || { log "build failed:"; grep -E "error:" "$TMP/build.txt" | head -20; exit 1; }
  install_app || exit 1
<<<<<<< HEAD
  for i in $(seq 1 "${RUNS:-3}"); do
=======
  for i in 1 2 3; do
>>>>>>> origin/main
    [ "$MODE" = --stream-only ] || run "${LABEL_PREFIX}local-$i-$STAMP" NO ""
    run "${LABEL_PREFIX}wifi-$i-$STAMP" YES wifi
  done
fi
summary
log "=== done ==="
rm -rf "$TMP"
