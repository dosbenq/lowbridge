#!/bin/bash
# LB-003 timing runs. Usage (from repo root): bash scripts/stage0/lb-003/run_bench.sh
# Waits (polling every 120 s, up to 20 min) until no other process uses > 50% CPU,
# then runs everything strictly sequentially, logging load before/after.
set -u
cd "$(dirname "$0")/../../.."
D=data/lb003; L=$D/logs; mkdir -p $L
S=scripts/stage0/lb-003
busy() { ps -Ao pcpu=,pid=,command= -r | awk -v me=$$ '$1>50 && $2!=me' | grep -v "ps -Ao" | head -3; }
for i in $(seq 1 10); do
  b=$(busy)
  { date; uptime; echo "busy: ${b:-none}"; } >> $L/wait.log
  [ -z "$b" ] && break
  sleep 120
done
{ date; uptime; ps -Ao pcpu,rss,comm -r | head -6; } > $L/load_before.txt

/usr/bin/time -l uv run --with scipy python -I $S/build_graph.py data/osm/north-carolina-latest.osm.pbf $D > $L/build.out 2> $L/build.time
md5 -q $D/graph.bin > $L/graph.md5
swiftc -O $S/bidij.swift -o $D/bidij_swift
# baselines (process with nothing loaded)
/usr/bin/time -l $D/bidij_swift > $L/swift_base.out 2> $L/swift_base.time
uv run /usr/bin/time -l python -I -c "import numpy" > $L/py_base.out 2> $L/py_base.time
# load only
/usr/bin/time -l $D/bidij_swift $D/graph.bin $D/pairs.bin /dev/null 0 > $L/swift_load.out 2> $L/swift_load.time
uv run /usr/bin/time -l python -I $S/bidij.py $D/graph.bin $D/pairs.bin /dev/null 0 > $L/py_load.out 2> $L/py_load.time
# full runs: Swift x3, Python x1 (all 1000 pairs)
for r in 1 2 3; do
  /usr/bin/time -l $D/bidij_swift $D/graph.bin $D/pairs.bin $D/swift_run$r.csv 1000 > $L/swift_run$r.out 2> $L/swift_run$r.time
done
{ date; uptime; } > $L/load_mid.txt
uv run /usr/bin/time -l python -I $S/bidij.py $D/graph.bin $D/pairs.bin $D/python_run1.csv 1000 > $L/py_run1.out 2> $L/py_run1.time
{ date; uptime; ps -Ao pcpu,rss,comm -r | head -6; } > $L/load_after.txt
uv run --with scipy python -I $S/check.py $D/graph.bin $D/swift_run1.csv $D/python_run1.csv $D/check.json 20 > $L/check.out 2>&1
echo DONE >> $L/wait.log
