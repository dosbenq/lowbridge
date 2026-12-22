#!/bin/sh
# Route a run set under the shipped constants and, on the same loaded roads, under the ones before NAV-3: route_pair.sh <set> [bin] [jobs].
# Writes data/nav3/<set>.after.jsonl and data/nav3/<set>.before.jsonl. The corridor is the shipped model's; the old model is routed inside it.
set -e
cd "$(dirname "$0")/../.."
SET=$1; BIN=${2:-engine/swift/LowbridgeEngine/.build/release/lowbridge-cells}
python3 -c "import sys, json; sys.path.insert(0, 'scripts/nav3'); import retime; json.dump(retime.BASE, open('data/nav3/params_before.json', 'w'))"
scripts/nav3/route_set.sh "$SET" pair ml/typical/us_typical_speeds.json,data/nav3/params_before.json "$BIN" "${3:-4}"
python3 - "$SET" <<'P'
import json, sys
s = sys.argv[1]
with open(f"data/nav3/{s}.after.jsonl", "w") as a, open(f"data/nav3/{s}.before.jsonl", "w") as b:
    for line in open(f"data/nav3/{s}.pair.jsonl"):
        (b if "before" in json.loads(line)["params"] else a).write(line)
P
wc -l data/nav3/"$SET".after.jsonl data/nav3/"$SET".before.jsonl
