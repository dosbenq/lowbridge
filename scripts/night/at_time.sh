#!/usr/bin/env bash
# One-shot "run this at a wall-clock time" for unattended nights (no launchd/cron): sleeps in 30 s steps (so a Mac sleep/wake
# cannot overshoot by much), then runs the command in the given directory. Start it with nohup.
#   nohup scripts/night/at_time.sh "2026-12-16 07:45" America/New_York <workdir> <log> -- <command...> &
set -u
WHEN="$1"; TZNAME="$2"; DIR="$3"; LOG="$4"; shift 5   # the 5th word is the literal "--"
TARGET=$(TZ="$TZNAME" date -j -f "%Y-%m-%d %H:%M" "$WHEN" +%s)
echo "[$(date '+%F %T %Z')] waiting for $WHEN $TZNAME (epoch $TARGET), then: $*" >> "$LOG"
while [ "$(date +%s)" -lt "$TARGET" ]; do sleep 30; done
echo "[$(date '+%F %T %Z')] starting" >> "$LOG"
cd "$DIR" && "$@" >> "$LOG" 2>&1
echo "[$(date '+%F %T %Z')] exit $?" >> "$LOG"
