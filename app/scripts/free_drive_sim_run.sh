#!/bin/zsh
# LB-046: the free-drive GPX drive in a simulator, with CPU and frame rate measured (results/m5/LB-046.md).
#   SIM=<udid> app/scripts/free_drive_sim_run.sh <label> [launch args...]
#   e.g.  free_drive_sim_run.sh off -freeDriveAuto NO       (baseline: map and location puck only)
#         free_drive_sim_run.sh on                          (free drive starts by itself)
# Launches the installed app (run sim_data.sh --build first) with the voice muted and -fps, plays app/scripts/free-drive.gpx
# with `simctl location` (15 m/s, one fix a second, as play_drive.sh does), and every 5 s samples the app's process CPU time
# and memory (`ps`, pid from the launch). Writes data/lb046/sim/<label>.{log,cpu.csv} and prints a summary: mean CPU of one
# core, mean and worst frame rate, and the free-drive cost per fix. Simulator CPU is the Mac's, not an iPhone's energy:
# use it to compare two runs, not as battery life.
set -euo pipefail
ROOT=${0:A:h:h:h}
SIM=${SIM:?set SIM to the simulator UDID}
BUNDLE=app.lowbridge.Lowbridge
LABEL=${1:?label}; shift
OUT=$ROOT/data/lb046/sim
mkdir -p $OUT
GPX=$ROOT/app/scripts/free-drive.gpx
LOG=$OUT/$LABEL.log CSV=$OUT/$LABEL.cpu.csv

xcrun simctl terminate $SIM $BUNDLE 2>/dev/null || true
xcrun simctl location $SIM clear
xcrun simctl location $SIM set $(grep -o 'lat="[^"]*" lon="[^"]*"' $GPX | head -1 | sed -E 's/lat="([^"]*)" lon="([^"]*)"/\1,\2/')
xcrun simctl launch --console $SIM $BUNDLE -voiceMuted YES -fps YES "$@" > $LOG 2>&1 &
sleep 4
PID=$(xcrun simctl spawn $SIM launchctl list | awk -v b=UIKitApplication:$BUNDLE '$3 ~ b {print $1; exit}')
[[ -n $PID && $PID != - ]] || { echo "app not running"; exit 1; }
echo "pid $PID"
for i in {1..40}; do grep -q ENGINE_PREPARE $LOG && break; sleep 1; done  # the snap index is built before the drive starts
grep -o 'lat="[^"]*" lon="[^"]*"' $GPX | sed -E 's/lat="([^"]*)" lon="([^"]*)"/\1,\2/' |
  xcrun simctl location $SIM start --speed=15 --interval=1 -  # returns at once; the simulator keeps playing
DRIVE_S=$(python3 -I - $GPX <<'PY'
import math, re, sys
p = [(float(a), float(b)) for a, b in re.findall(r'lat="([^"]*)" lon="([^"]*)"', open(sys.argv[1]).read())]
print(int(sum(111195 * math.hypot(a[0] - b[0], (a[1] - b[1]) * math.cos(math.radians(a[0]))) for a, b in zip(p, p[1:])) / 15) + 5)
PY
)
echo "t_s,cpu_time_s,rss_mb" > $CSV
START=$SECONDS
cputime() { ps -o cputime= -p $PID | awk -F'[:.]' '{ if (NF == 3) print $1*60 + $2 + $3/100; else print $1*3600 + $2*60 + $3 + $4/100 }'; }
while (( SECONDS - START < DRIVE_S + ${TAIL_S:-0} )); do  # TAIL_S: keep sampling after the drive (the car stands still; free drive ends after its stopped time)
  echo "$((SECONDS - START)),$(cputime),$(( $(ps -o rss= -p $PID) / 1024 ))" >> $CSV
  sleep 5
done
xcrun simctl location $SIM clear
python3 -I - $CSV $LOG <<'PY'
import re, sys
rows = [l.strip().split(",") for l in open(sys.argv[1]).read().splitlines()[1:]]
t = [float(r[0]) for r in rows]; c = [float(r[1]) for r in rows]; m = [float(r[2]) for r in rows]
log = open(sys.argv[2]).read()
fps = [float(x) for x in re.findall(r"^fps ([0-9.]+)", log, re.M)]
cost = [(float(a), float(b)) for a, b in re.findall(r"FREE_DRIVE_COST 30 fixes avg ([0-9.]+) ms max ([0-9.]+) ms", log)]
print(f"drive {t[-1]:.0f} s, CPU {100 * (c[-1] - c[0]) / (t[-1] - t[0]):.1f}% of one core (mean), memory {m[0]:.0f} -> {m[-1]:.0f} MB")
if fps: print(f"frame rate: mean {sum(fps) / len(fps):.1f} fps, worst second {min(fps):.0f} fps, {len(fps)} seconds sampled")
if cost: print(f"free drive per fix on the main thread: mean {sum(a for a, _ in cost) / len(cost):.2f} ms, worst {max(b for _, b in cost):.2f} ms ({len(cost)} x 30 fixes)")
print("free drive on/off lines:", re.findall(r"FREE_DRIVE (?:on|off)[^\n]*", log))
PY
