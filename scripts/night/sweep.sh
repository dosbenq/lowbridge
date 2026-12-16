#!/usr/bin/env bash
# Overnight route-quality sweep (no TomTom): a bigger seeded NC trip set vs OSRM and Valhalla, plus the weird-route detectors, for the
# current main cost model and for intersection_costs on (an engine built from story/LB-198, where it is the default).
#   nohup nice -n 10 scripts/night/sweep.sh > data/night/sweep/sweep.log 2>&1 &
# Env: ENG_MAIN, ENG_ON (lowbridge-route binaries), GRAPH, SEED (default 3000), SCALE (6 = 3,000 trips), OSRM_PORT (default 5188), JOBS (3).
# Output (data/night/sweep, not committed): trips3000.json, compare_<mode>.csv/.json/.log, weird_<mode>.json/.log, summary.md.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/data/night/sweep"; mkdir -p "$OUT"
ENG_MAIN="${ENG_MAIN:-$ROOT/engine/swift/LowbridgeEngine/.build/release/lowbridge-route}"
ENG_ON="${ENG_ON:?path to the lowbridge-route built from story/LB-198}"
GRAPH="${GRAPH:-$ROOT/data/lb082/north-carolina.graph}"
SEED="${SEED:-3000}"; SCALE="${SCALE:-6}"; JOBS="${JOBS:-3}"
export OSRM_PORT="${OSRM_PORT:-5188}"
PYQ="$ROOT/data/lb192/venv/bin/python"     # shapely, pyproj, pyvalhalla (scripts/rq/routers.sh setup)
PY="$ROOT/.venv/bin/python"                 # numpy, scipy (uv sync)
stamp() { echo "[$(date '+%F %T')] $*"; }
OSRM_PID=""
stop_osrm() {
  if [ -n "$OSRM_PID" ] && kill -0 "$OSRM_PID" 2>/dev/null; then kill "$OSRM_PID"; stamp "stopped osrm-routed $OSRM_PID"; fi
  rm -f "$ROOT/data/lb192/osrm/osrm.pid"
  OSRM_PID=""
}
trap stop_osrm EXIT

cat > "$OUT/meta.json" <<JSON
{"graph": "${GRAPH#$ROOT/}", "seed": $SEED, "trips": "see trips3000.json", "engine_main": "$(git -C "$ROOT" rev-parse --short HEAD) (origin/main)", "engine_on": "$(git -C "$(dirname "$ENG_ON")/../../../../.." rev-parse --short HEAD 2>/dev/null) (origin/story/LB-198)", "started": "$(date '+%F %T %Z')"}
JSON

if [ ! -f "$OUT/trips3000.json" ]; then
  stamp "generating trips (seed $SEED, x$SCALE)"
  "$PY" "$ROOT/scripts/rq/make_trips.py" --graph "$GRAPH" --engine "$ENG_MAIN" --seed "$SEED" --scale "$SCALE" --out "$OUT/trips3000.json" || { stamp "trip generation failed"; exit 1; }
fi

stamp "starting OSRM on :$OSRM_PORT"
"$ROOT/scripts/rq/routers.sh" start; OSRM_PID="$(cat "$ROOT/data/lb192/osrm/osrm.pid" 2>/dev/null)"
sleep 20
curl -s "http://127.0.0.1:$OSRM_PORT/route/v1/driving/-78.6,35.9;-78.5,35.95?overview=false" | head -c 80; echo

for mode in default intersections; do
  [ "$mode" = default ] && ENG="$ENG_MAIN" || ENG="$ENG_ON"
  stamp "compare $mode ($ENG)"
  "$PYQ" "$ROOT/scripts/rq/compare.py" --trips "$OUT/trips3000.json" --out "$OUT/compare_$mode" --graph "$GRAPH" --engine "$ENG" \
      --osrm-url "http://127.0.0.1:$OSRM_PORT" > "$OUT/compare_$mode.log" 2>&1 || stamp "compare $mode failed (see its log)"
done
stop_osrm
python3 "$ROOT/scripts/night/sweep_summary.py" "$OUT" > /dev/null 2>&1

for mode in default intersections; do
  [ "$mode" = default ] && ENG="$ENG_MAIN" || ENG="$ENG_ON"
  stamp "weird routes $mode"
  "$PY" "$ROOT/tests/rq/weird_routes.py" --graph "$GRAPH" --trips "$OUT/trips3000.json" --bin "$ENG" --jobs "$JOBS" --report-only \
      --json "$OUT/weird_$mode.json" > "$OUT/weird_$mode.log" 2>&1 || stamp "weird $mode failed (see its log)"
  python3 "$ROOT/scripts/night/sweep_summary.py" "$OUT" > /dev/null 2>&1   # partial summary after each stage
done
python3 "$ROOT/scripts/night/sweep_summary.py" "$OUT"
touch "$OUT/DONE"; stamp "done"
