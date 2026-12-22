#!/usr/bin/env bash
# Archive Lowbridge for TestFlight, or prove the project archives without a team. See scripts/release/README.md.
#
#   scripts/release/archive.sh --no-sign            Release archive for generic iOS, no team, no signing (CI / sanity check)
#   scripts/release/archive.sh --simulator          Release archive for the iOS Simulator, no team
#   scripts/release/archive.sh --team ABCDE12345    signed archive + export of an App Store Connect .ipa
#   scripts/release/archive.sh --team ... --upload  also upload to App Store Connect (TestFlight)
#
# Options: --build N (default: commit count of HEAD), --version X.Y.Z (default: the project's MARKETING_VERSION),
#          --probe-export (with --no-sign: also try -exportArchive without a team; expect a signing-only failure),
#          --carplay (apply Lowbridge/CarPlay/CarPlay.entitlements; only once Apple has granted com.apple.developer.carplay-maps),
#          --out DIR (default build/release).
# The team id comes from --team, $DEVELOPMENT_TEAM, or scripts/release/release.env (untracked). It is never written to a tracked file.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
[ -f scripts/release/release.env ] && . scripts/release/release.env   # untracked
MODE=signed; PROBE=0; UPLOAD=0; CARPLAY=0; OUT="build/release"; BUILD="$(git rev-list --count HEAD)"; VERSION=""
TEAM="${DEVELOPMENT_TEAM:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --team) TEAM="$2"; shift 2 ;;
    --no-sign) MODE=nosign; shift ;;
    --probe-export) PROBE=1; shift ;;   # with --no-sign: also run -exportArchive, which must fail only on signing
    --simulator) MODE=sim; shift ;;
    --upload) UPLOAD=1; shift ;;
    --carplay) CARPLAY=1; shift ;;
    --build) BUILD="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) sed -n 2,16p "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

PROJECT=app/Lowbridge/Lowbridge.xcodeproj
ARCHIVE="$OUT/Lowbridge.xcarchive"
mkdir -p "$OUT"; rm -rf "$ARCHIVE"
ARGS=(-project "$PROJECT" -scheme Lowbridge -configuration Release -archivePath "$ARCHIVE" CURRENT_PROJECT_VERSION="$BUILD")
[ -n "$VERSION" ] && ARGS+=(MARKETING_VERSION="$VERSION")
[ "$CARPLAY" = 1 ] && ARGS+=(LOWBRIDGE_DEVICE_ENTITLEMENTS=Lowbridge/CarPlay/CarPlay.entitlements)

case "$MODE" in
  nosign) DEST="generic/platform=iOS"; ARGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO) ;;
  sim)    DEST="generic/platform=iOS Simulator"; ARGS+=(CODE_SIGNING_ALLOWED=NO) ;;
  signed)
    [ -n "$TEAM" ] || { echo "No team id: use --team, DEVELOPMENT_TEAM, or scripts/release/release.env (or --no-sign)." >&2; exit 2; }
    DEST="generic/platform=iOS"; ARGS+=(DEVELOPMENT_TEAM="$TEAM" -allowProvisioningUpdates) ;;
esac
AUTH=()
if [ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
  AUTH=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

echo "== archive ($MODE, build $BUILD)"
xcodebuild archive "${ARGS[@]}" -destination "$DEST" ${AUTH[@]+"${AUTH[@]}"} | tail -n 40
[ -d "$ARCHIVE" ] || { echo "archive failed" >&2; exit 1; }
if [ "$MODE" = sim ] || { [ "$MODE" = nosign ] && [ "$PROBE" = 0 ]; }; then echo "archive: $ARCHIVE (unsigned; not exported)"; exit 0; fi

# exportOptions.plist is generated here so the team id never lands in a tracked file.
OPTS="$OUT/exportOptions.plist"
cat > "$OPTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyLists-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$([ "$UPLOAD" = 1 ] && echo upload || echo export)</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>${TEAM:-NOTEAM}</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
echo "== exportArchive ($([ "$UPLOAD" = 1 ] && echo upload || echo export))"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" -exportOptionsPlist "$OPTS" -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"}
echo "done: $OUT/export"
