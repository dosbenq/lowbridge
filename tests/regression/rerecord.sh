#!/bin/sh
# Re-record every expectation after an intended routing or guidance change, then review `git diff`.
set -e
cd "$(dirname "$0")/../.."
(cd engine/swift/LowbridgeEngine && swift build -c release --product lowbridge-route)
python3 tests/regression/run.py --record --bin engine/swift/LowbridgeEngine/.build/release/lowbridge-route
(cd app/Guidance && LB_RECORD=1 swift test --filter DriveReplayTests)
git diff --stat -- tests/regression app/Guidance/Tests
