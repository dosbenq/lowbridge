#!/bin/bash
# LB-074: build Lowbridge (Release), install it on a connected iPhone, run the landmark measuring mode, fetch and summarise.
#
#   app/Lowbridge/run_landmarks_on_device.sh            # the one connected physical iPhone
#   DEVICE=<name or UDID> app/Lowbridge/run_landmarks_on_device.sh
#
# Env: DEVELOPMENT_TEAM (your Apple team id; omit if Xcode already has a team selected for the project),
#      ALLOW_PROVISIONING=1 (let xcodebuild create or refresh signing assets through Xcode's own account),
#      OUT (default data/lb074/device), WAIT_MIN (default 10), STYLE (default night).
# Needs: iPhone connected by cable, unlocked, trusted, Developer Mode on, and the NC map (nc.pmtiles) already in the
# app's Documents. The script installs OVER the existing app (same bundle id) and never uninstalls it, so the map data,
# places and settings stay. Voice is muted with a launch argument only; nothing is written to the phone's settings.
# Keep the phone unlocked, on the charger is fine, and the app in front while it runs (about 4 minutes).
set -euo pipefail
cd "$(dirname "$0")/../.."
BUNDLE=app.lowbridge.Lowbridge
OUT=${OUT:-data/lb074/device}
WAIT_MIN=${WAIT_MIN:-10}
STYLE=${STYLE:-night}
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

# 2. build for the device (Release: the numbers should match what a driver gets)
ARGS=(-project app/Lowbridge/Lowbridge.xcodeproj -scheme Lowbridge -configuration Release
  -destination "id=$DEV" -derivedDataPath "$OUT/build")
[ -n "${DEVELOPMENT_TEAM:-}" ] && ARGS+=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
[ "${ALLOW_PROVISIONING:-}" = 1 ] && ARGS+=(-allowProvisioningUpdates)
xcodebuild "${ARGS[@]}" build | tail -n 5
APP="$OUT/build/Build/Products/Release-iphoneos/Lowbridge.app"

# 3. install over the existing app and launch the measuring mode (off pass, then on pass, then the lane stage)
xcrun devicectl device install app --device "$DEV" "$APP"
xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUNDLE" \
  -- -landmarkBench YES -style "$STYLE" -voiceMuted YES

# 4. wait for lb074-bench.json with "finished": true (poll every 15 s)
JSON="$OUT/lb074-bench.json"
fetch() {
  xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source Documents/lb074-bench.json --destination "$JSON" >/dev/null 2>&1
}
for _ in $(seq $((WAIT_MIN * 4))); do
  sleep 15
  rm -f "$JSON"
  if fetch && grep -q '"finished" : true' "$JSON"; then break; fi
done
[ -f "$JSON" ] || { echo "no lb074-bench.json fetched" >&2; exit 3; }

# 5. summarise against the go/no-go criteria in results/m8/LB-074.md
python3 - "$JSON" <<'PY' | tee "$OUT/summary.txt"
import json, sys
r = json.load(open(sys.argv[1]))
if "error" in r:
    sys.exit(f"bench error: {r['error']}")
if not r.get("finished"):
    print("WARNING: run did not finish; partial results")
# The map renders at most 60 fps (MapView's preferredFramesPerSecond), also on a 120 Hz screen, so windows are judged
# against that cap, not the display's maximum. Recomputed from the samples so older JSON files are judged the same way.
target = r.get("targetFPS") or min(r["maxFPS"], 60)
def at_target(p):
    s = p["samples"]
    return sum(x["displayFps"] >= 0.95 * target for x in s) / len(s) if s else 0
def worst(p):
    return min(p["samples"], key=lambda x: x["displayFps"]) if p["samples"] else {}
print(f"{r['model']} {r['system']} max {r['maxFPS']} fps (map target {target}), low power {r['lowPower']}, "
      f"thermal {r['thermalStart']} -> {r['thermalNow']}")
print(f"{'phase':22} {'median':>6} {'p5':>5} {'map':>5} {'at target':>9} {'peak MB':>8} {'drawn':>5}  worst window")
for p in r["phases"]:
    w = worst(p)
    print(f"{p['name']:22} {p['medianFps']:6.1f} {p['p5Fps']:5.1f} {p['medianMapFps']:5.1f} {at_target(p):9.0%} "
          f"{p['peakFootprintMB']:8.1f} {p['maxModelsDrawn']:5d}  {w.get('displayFps')} fps at t={w.get('t')} s, "
          f"longest frame {w.get('worstMs')} ms")
phase = {p["name"]: p for p in r["phases"]}
ok = True
for c in r.get("comparison", []):
    on, off = phase[c["path"] + "_on"], phase[c["path"] + "_off"]
    good = c["medianFpsDelta"] >= -2 and at_target(on) >= min(0.95, at_target(off)) and c["peakFootprintDeltaMB"] < 30
    ok &= good
    print(f"{c['path']:16} median {c['medianFpsDelta']:+.1f} fps, p5 {c['p5FpsDelta']:+.1f}, at target "
          f"{at_target(off):.0%} -> {at_target(on):.0%}, memory {c['peakFootprintDeltaMB']:+.1f} MB -> {'pass' if good else 'FAIL'}")
lane = r.get("laneStageModelsDrawn", -1)
ok &= lane == 0
print(f"lane stage models drawn: {lane} -> {'pass' if lane == 0 else 'FAIL'}")
hot = r["thermalNow"] in ("serious", "critical")
ok &= not hot
print(f"thermal at end: {r['thermalNow']} -> {'FAIL' if hot else 'pass'}")
print("GO" if ok else "NO-GO (see results/m8/LB-074.md)")
PY
