#!/bin/sh
# Aggregates of a candidate table on routes already made: try.sh <set> <routes.jsonl> <params.json|base> [lines]
cd "$(dirname "$0")/../.."
n=$(basename "$3" .json)
python3 scripts/nav3/retime.py "$2" "$3" "data/nav3/re.$1.$n.jsonl" && uv run python scripts/nav3/yardstick.py ask "$1" "re_$n" "data/nav3/re.$1.$n.jsonl"
