# NAV-15: does merged main build, and the offline drive

Main at 060b8ad (PRs 330, 331, 332, 333 merged). The Mac was at load average 400 to 950 from parallel agents, so everything ran very slowly.

| Check | Result |
|---|---|
| `xcodebuild` Debug, generic iOS Simulator, app scheme | **BUILD SUCCEEDED**, no errors, no fix needed (about 30 min wall under load) |
| `swift test` engine/swift/LowbridgeEngine | 191 tests, 0 failures (1603 s under load) |
| `swift test` app/* packages | started, not finished when this PR was opened (see "Not done") |
| `scripts/release/archive.sh --no-sign` (Release, generic iOS) | **ARCHIVE SUCCEEDED** (build 173), no fix needed |
| Offline 300 km drive with the connection cut at halfway | **not run** |

No source change was needed so far; this PR carries only the results and the phone checklist.

## Offline drive: plan, not done
Durham to Asheville (about 361 km) with `-route`, `-simDrive 1 -simSpeed 8`, `-cellNetCutFile <file>` created at the halfway point.
The app does not log drive progress, so the cut time would have to be estimated from wall time; a small `SimDrive` log line (km driven, blocked network reads) and a scripted miss after the cut
(`-simMiss` only covers the first route) are needed to prove "guidance and reroutes continue from cache". Both are small debug-only edits.

## Not done
- App package tests (some packages finished with 0 failures, the rest were still running), and the offline drive (above).
- Phone items: see `results/nav/phone-checklist.md`.
