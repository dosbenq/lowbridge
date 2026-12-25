#!/bin/zsh
# Look at the Beginner coaching in a simulator: plays short made-up drives (app/scripts/drives/beginner-*.jsonl, with stops at lights and
# signs, which the route simulator does not make) and takes a screenshot at every cue, named by its time and beat.
#   SIM=<udid> app/scripts/beginner_check.sh <out dir> [run ...]     runs: town light exit miss us proficient dark sounds (default: all but sounds)
# The app must be installed in SIM with location allowed. The routes come from the published cells, so it needs the network. Everything is
# silent but `sounds`, which plays the four sounds and the voice at the lowest volume for about 40 s.
# Writes <out>/<run>.log (the app's output) and <out>/<run>-*.png, and prints every spoken line and cue.
set -euo pipefail
ROOT=${0:A:h:h:h}
SIM=${SIM:?set SIM to the simulator UDID}
BUNDLE=app.lowbridge.Lowbridge
OUT=${1:?out dir}; shift; mkdir -p $OUT
RUNS=(${@:-town light exit miss us proficient dark})
TOWN=39.29686,-76.638591,39.263892,-76.687593
LIGHT=28.4721008,-81.4535499,28.358445,-81.511607
EXIT=28.3766132,-81.5056153,28.358445,-81.511607

LOGS="$(xcrun simctl get_app_container $SIM $BUNDLE data)/Library/Application Support/motion-logs"  # MotionRecorder.folder
mkdir -p "$LOGS"
cp $ROOT/app/scripts/drives/beginner-*.jsonl "$LOGS/"

# drive <run> <seconds> <launch args...>: launches the app, takes the screenshots while it runs, stops it.
drive() {
  local run=$1 secs=$2 log=$OUT/$1.log n=0 seen=0 missed=0 line beat; shift 2
  xcrun simctl terminate $SIM $BUNDLE 2>/dev/null || true
  xcrun simctl launch --console-pty $SIM $BUNDLE -simDrive 1 "$@" > $log 2>&1 &
  local pid=$! start=0 t0=$SECONDS
  while (( start == 0 && SECONDS - t0 < 180 )) || (( start > 0 && SECONDS - start < secs )); do
    (( start == 0 )) && grep -q "^VOICE" $log && start=$SECONDS
    local total=$(grep -c "^VOICE_COACH" $log || true)
    if (( total > seen )); then
      seen=$total; line=$(grep "^VOICE_COACH" $log | tail -1); beat=$(echo $line | sed -E 's/.* muted=[01] ([a-zA-Z]+):.*/\1/')
      sleep 0.6; shot $run $((SECONDS - start)) $beat
      [[ $beat == look || $beat == moving ]] && { sleep 1.2; shot $run $((SECONDS - start)) $beat-2 }
    fi
    # the missed-turn card comes with a turn-voice line, not a coach line
    if (( ! missed )) && grep -q "^VOICE .*That's okay" $log; then missed=1; sleep 0.6; shot $run $((SECONDS - start)) missed; fi
    if [[ $run == proficient ]] && (( SECONDS - t0 > n * 20 )); then n=$((n + 1)); shot $run $((SECONDS - t0)) plain; fi
    sleep 0.2
  done
  xcrun simctl terminate $SIM $BUNDLE 2>/dev/null || true
  wait $pid 2>/dev/null || true
  echo "== $run: $(ls $OUT | grep -c "^$run-.*png" || true) screenshots"
  grep -E "^VOICE|^COACH|REROUTE" $log | cut -c1-200 || true
}
shot() { xcrun simctl io $SIM screenshot $OUT/$1-$(printf %03d $2)-$3.png >/dev/null 2>&1 || true }

silent=(-voiceMuted YES -voiceSoundsOnly NO)
beginner=(-driverLevel beginner)
for run in $RUNS; do
  case $run in
    town) drive town 350 $silent $beginner -route $TOWN -simLog beginner-baltimore.jsonl ;;
    light) drive light 165 $silent $beginner -route $LIGHT -simLog beginner-orlando-light.jsonl ;;
    exit) drive exit 165 $silent $beginner -route $EXIT -simLog beginner-orlando-exit.jsonl ;;
    miss) drive miss 110 $silent $beginner -route $TOWN -simMiss 1 ;;
    us) drive us 110 $silent -driverLevel newToUS -route $TOWN -simLog beginner-baltimore.jsonl ;;
    proficient) drive proficient 110 $silent -driverLevel proficient -route $TOWN -simLog beginner-baltimore.jsonl ;;
    dark) xcrun simctl ui $SIM appearance dark; drive dark 100 $silent $beginner -route $TOWN -simLog beginner-baltimore.jsonl; xcrun simctl ui $SIM appearance light ;;
    sounds) drive sounds 40 -voiceMuted NO -voiceVolume 0.3 $beginner -route $LIGHT -simLog beginner-orlando-light.jsonl ;;
    *) echo "unknown run $run"; exit 1 ;;
  esac
done
