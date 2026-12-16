#!/bin/bash
# LB-061: build the parser spike, install it on a connected iPhone, run the 60 cases, fetch and score the results.
#
#   app/ParserSpike/run_on_device.sh            # the one connected physical iPhone
#   DEVICE=<name or UDID> app/ParserSpike/run_on_device.sh
#
# Env: DEVELOPMENT_TEAM (your Apple team id; omit if Xcode already has a team selected for the project),
#      ALLOW_PROVISIONING=1 (let xcodebuild create or refresh signing assets through Xcode's own account),
#      SET (gate|dev|fresh), STRATEGY (LB-061: atomic|flat|gated|text; LB-080: narrowlex (the gate run), narrow, narrowplain, narrow1, narrowsplit; or a comma list), OUT (default
#      data/lb061/device-SET-STRATEGY, or data/lb088/... for the narrow strategies (data/lb080/ in LB-080)), WAIT_MIN (default 20).
# LB-088: SET=fresh is the held-out set (tests/voice/fresh_requests.jsonl, one gate run only); narrow* outputs go to data/lb088/.
# LB-080: a narrow* strategy runs only the request cases and is scored with --fields destination,stops,times; it also
# writes <strategy>-raw (the model's answer and the time rules, without the stop rules) for comparison.
# Needs: iPhone connected by cable, unlocked, trusted, Developer Mode on, Apple Intelligence on (model downloaded).
# Keep the phone unlocked and the app in front while it runs (about 1-3 minutes).
set -euo pipefail
cd "$(dirname "$0")/../.."
BUNDLE=app.lowbridge.ParserSpike
SET=${SET:-gate}              # gate: tests/voice/requests.jsonl (the 60 LB-060 cases); dev: tests/voice/dev_requests.jsonl (tuning set); fresh: tests/voice/fresh_requests.jsonl (LB-088 held-out)
STRATEGY=${STRATEGY:-atomic}    # atomic (one small call per question), flat (one call), or a comma list to compare in one run
DIR=data/lb061
case "$STRATEGY" in narrow*) DIR=data/lb088 ;; esac
OUT=${OUT:-$DIR/device-$SET-${STRATEGY//,/+}}
REQUESTS=tests/voice/requests.jsonl
[ "$SET" = dev ] && REQUESTS=tests/voice/dev_requests.jsonl
[ "$SET" = fresh ] && REQUESTS=tests/voice/fresh_requests.jsonl
WAIT_MIN=${WAIT_MIN:-20}
mkdir -p "$OUT"

# 1. pick the physical device
LIST=$(mktemp)
xcrun devicectl list devices --json-output "$LIST" >/dev/null 2>&1 || true
DEV=$(DEVICE="${DEVICE:-}" python3 - "$LIST" <<'PY'
import json, os, sys
want = os.environ.get("DEVICE", "")
try:
    ds = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    ds = []
ok = []
for d in ds:
    hp, cp = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hp.get("reality") == "simulated" or hp.get("platform") != "iOS":
        continue
    if cp.get("tunnelState") == "unavailable" and cp.get("pairingState") != "paired":
        continue
    if want and want not in (d.get("identifier"), d.get("deviceProperties", {}).get("name"), hp.get("udid")):
        continue
    ok.append(d)
if len(ok) == 1:
    print(ok[0]["identifier"])
PY
)
rm -f "$LIST"
if [ -z "$DEV" ]; then
  echo "No single physical iPhone found. Connect it by cable, unlock it, tap Trust, enable Developer Mode" >&2
  echo "(Settings > Privacy & Security > Developer Mode), or set DEVICE=<name or UDID>. Then: xcrun devicectl list devices" >&2
  exit 2
fi
echo "device: found a connected iPhone"

# 2. build for the device
ARGS=(-project app/ParserSpike/ParserSpike.xcodeproj -scheme ParserSpike -configuration Release
  -destination "id=$DEV" -derivedDataPath "$OUT/build")
[ -n "${DEVELOPMENT_TEAM:-}" ] && ARGS+=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
[ "${ALLOW_PROVISIONING:-}" = 1 ] && ARGS+=(-allowProvisioningUpdates)
xcodebuild "${ARGS[@]}" build | tail -n 5
APP="$OUT/build/Build/Products/Release-iphoneos/ParserSpike.app"

# 3. install and launch (autorun starts the 60 cases at once)
xcrun devicectl device install app --device "$DEV" "$APP"
xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUNDLE" -- -autorun -set "$SET" -strategy "$STRATEGY"

# 4. wait for lb061-summary.json with "finished": true (poll every 15 s)
fetch() {
  xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source "Documents/$1" --destination "$OUT/$1" >/dev/null 2>&1
}
for _ in $(seq $((WAIT_MIN * 4))); do
  sleep 15
  rm -f "$OUT/lb061-summary.json"
  if fetch lb061-summary.json && grep -q '"finished" : true' "$OUT/lb061-summary.json"; then break; fi
  if [ -f "$OUT/lb061-summary.json" ] && grep -q '"error"' "$OUT/lb061-summary.json"; then break; fi
done
cat "$OUT/lb061-summary.json"

# 5. score each strategy
for st in ${STRATEGY//,/ }; do
  case "$st" in
    narrow*)
      for f in "$st" "$st-raw"; do
        fetch "lb061-outputs-$f.jsonl"
        echo "== $f"
        uv run scripts/voice/score.py "$OUT/lb061-outputs-$f.jsonl" --requests "$REQUESTS" --fields destination,stops,times \
          --min-field-accuracy 0.9 | tee "$OUT/score-$f.txt" || true
      done ;;
    *)
      fetch "lb061-outputs-$st.jsonl"
      echo "== $st"
      uv run scripts/voice/score.py "$OUT/lb061-outputs-$st.jsonl" --requests "$REQUESTS" --min-field-accuracy 0.9 | tee "$OUT/score-$st.txt" || true ;;
  esac
done
