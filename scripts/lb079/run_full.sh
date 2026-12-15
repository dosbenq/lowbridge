#!/bin/zsh
# Restaurant search regression (LB-079, #230) on a full search index, through the same LowbridgeSearch code the app uses.
#   scripts/lb079/run_full.sh [INDEX] [repeats]     default INDEX data/m8/north-carolina.search.sqlite
# Prints a markdown table (expected vs first result, latency) and the hit rate; then runs the XCTest checks on the same index
# (>= 95% in the top 5, no empty result, every category word finds something at every focus). CI runs the same list on a
# ~3k-row fixture (RestaurantSearchTests); regenerate both with make_restaurant_queries.py.
set -euo pipefail
ROOT=${0:A:h:h:h}
INDEX=${1:-$ROOT/data/m8/north-carolina.search.sqlite}
INDEX=${INDEX:A}
cd $ROOT/app/Search
swift build -c release --product search-bench >/dev/null
.build/release/search-bench $INDEX Tests/LowbridgeSearchTests/restaurant_queries.json ${2:-5}
LOWBRIDGE_SEARCH_INDEX=$INDEX swift test --filter 'RestaurantSearchTests/test.*OnRealIndex' 2>&1 | grep -E "restaurant queries|error|Executed" | tail -n 20
