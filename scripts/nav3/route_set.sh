#!/bin/sh
# Route a run set through the US cells, in parallel slices: route_set.sh <set> <name> [params.json] [bin] [jobs]. Writes data/nav3/<set>.<name>.jsonl
# (our own routes only). A trip run at several times of day is routed once per time.
set -e
cd "$(dirname "$0")/../.."
SET=$1; NAME=$2; PARAMS=$3; BIN=${4:-engine/swift/LowbridgeEngine/.build/release/lowbridge-cells}; J=${5:-3}
uv run python scripts/nav3/runset.py "$SET" "data/nav3/$SET.run.json"
i=0; pids=""
while [ $i -lt "$J" ]; do
  nice "$BIN" calibrate data/ww20/cells "data/nav3/$SET.run.json" "data/nav3/$SET.$NAME.$i.part" --config auto,end4,pop30 ${PARAMS:+--params "$PARAMS"} --slice $i/"$J" >/dev/null & pids="$pids $!"
  i=$((i + 1))
done
for p in $pids; do wait "$p"; done
cat data/nav3/"$SET.$NAME".*.part > "data/nav3/$SET.$NAME.jsonl"; rm data/nav3/"$SET.$NAME".*.part
wc -l "data/nav3/$SET.$NAME.jsonl"
