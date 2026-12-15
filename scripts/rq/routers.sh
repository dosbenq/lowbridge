#!/usr/bin/env bash
# LB-192: build and run OSRM and Valhalla locally from the same NC extract the Lowbridge graph was built from.
#
# The issue says "in Docker". The owner's Mac has no Docker or Homebrew (installing them needs sudo and licence terms),
# so this uses the projects' own official Python wheels instead, in a uv-managed venv, no sudo:
#   pyvalhalla   (valhalla/valhalla repo; tile builder, valhalla_service, python Actor)
#   osrm-bindings (Project-OSRM/osrm-backend repo; ships osrm-extract/partition/customize/routed and the car.lua profile)
# They are the same C++ code the Docker images run. Versions are pinned in scripts/rq/requirements.txt.
#
# Usage:
#   scripts/rq/routers.sh setup    create the venv in data/lb192/venv and install the pinned wheels
#   scripts/rq/routers.sh build    build OSRM (MLD, car profile) and Valhalla tiles from the pbf (slow, once)
#   scripts/rq/routers.sh start    start osrm-routed on :5101 in the background (Valhalla runs in-process, see compare.py)
#   scripts/rq/routers.sh stop
#   scripts/rq/routers.sh status
# Env: LB_PBF (default data/osm/north-carolina-latest.osm.pbf), LB_OUT (default data/lb192)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PBF="${LB_PBF:-$ROOT/data/osm/north-carolina-latest.osm.pbf}"
OUT="${LB_OUT:-$ROOT/data/lb192}"
VENV="$OUT/venv"
PORT="${OSRM_PORT:-5101}"
SP="$VENV/lib/python3.12/site-packages"
OSRM_BIN="$SP/osrm/bin"
OSRM_DIR="$OUT/osrm"
VAL_DIR="$OUT/valhalla"

case "${1:-}" in
setup)
  mkdir -p "$OUT"
  uv venv --python 3.12 "$VENV"
  uv pip install --python "$VENV/bin/python" -r "$ROOT/scripts/rq/requirements.txt"
  ;;
build)
  mkdir -p "$OSRM_DIR" "$VAL_DIR"
  if [ ! -f "$OSRM_DIR/nc.osrm.mldgr" ]; then
    ln -sf "$PBF" "$OSRM_DIR/nc.osm.pbf"
    "$OSRM_BIN/osrm-extract" -p "$SP/osrm/share/profiles/car.lua" "$OSRM_DIR/nc.osm.pbf"
    "$OSRM_BIN/osrm-partition" "$OSRM_DIR/nc.osrm"
    "$OSRM_BIN/osrm-customize" "$OSRM_DIR/nc.osrm"
  fi
  if [ ! -f "$VAL_DIR/valhalla.json" ]; then
    "$VENV/bin/valhalla_build_config" --mjolnir-tile-dir "$VAL_DIR/tiles" --mjolnir-timezone "$VAL_DIR/tz.sqlite" \
      --mjolnir-admin "$VAL_DIR/admin.sqlite" --mjolnir-transit-dir "$VAL_DIR/transit" \
      --mjolnir-include-bicycle false --mjolnir-include-pedestrian false --mjolnir-data-processing-use-admin-db false \
      > "$VAL_DIR/valhalla.json"
  fi
  if [ ! -d "$VAL_DIR/tiles/2" ]; then
    "$SP/valhalla/bin/valhalla_build_tiles" -c "$VAL_DIR/valhalla.json" "$PBF"
  fi
  ;;
start)
  [ -f "$OSRM_DIR/osrm.pid" ] && kill -0 "$(cat "$OSRM_DIR/osrm.pid")" 2>/dev/null && { echo "already running"; exit 0; }
  nohup "$OSRM_BIN/osrm-routed" --algorithm mld --port "$PORT" --max-viaroute-size 100 "$OSRM_DIR/nc.osrm" \
    > "$OSRM_DIR/routed.log" 2>&1 &
  echo $! > "$OSRM_DIR/osrm.pid"
  echo "osrm-routed on http://127.0.0.1:$PORT (pid $(cat "$OSRM_DIR/osrm.pid"))"
  ;;
stop)
  [ -f "$OSRM_DIR/osrm.pid" ] && kill "$(cat "$OSRM_DIR/osrm.pid")" 2>/dev/null || true
  rm -f "$OSRM_DIR/osrm.pid"
  ;;
status)
  [ -f "$OSRM_DIR/osrm.pid" ] && kill -0 "$(cat "$OSRM_DIR/osrm.pid")" 2>/dev/null && echo "osrm up" || echo "osrm down"
  [ -d "$VAL_DIR/tiles/2" ] && echo "valhalla tiles built" || echo "valhalla tiles missing"
  ;;
*) sed -n 2,18p "$0"; exit 2 ;;
esac
