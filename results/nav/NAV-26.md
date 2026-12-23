# NAV-26: short final check of main before the first iPhone version

**Commit checked: `bec4225`** (main with #373 road data, #374, #375). Release only, one run, simulator (iPhone 17, iOS 27.2). The app was built once in Release and installed only from a copy of that build. Mac load was high (other jobs running), so times are indicative.

| Check | Result |
|---|---|
| Release build for the simulator | succeeded, 0 errors, 97 warnings |
| UI suite, Release (all classes incl. CoreFlow, Diagnostics, AlongRoute) | **26 of 26 pass** (793 s) |
| Drive 1, normal trip to arrival (Durham fixture) | arrived, arrival card shown, `ARRIVAL side=right`, no crash |
| Drive 2, trip with one stop (Chicago to Milwaukee via Waukegan, 150 km, ×8) | "You have arrived at stop 1", then "You have arrived" at 948 s, no crash |
| Drive 3, New York to Los Angeles, 10 minutes at ×8 | first stretch shown after 1.8 s (65 km, 9.8 MB); whole route planned in 45.8 s (176.8 MB read, was 302 MB before #373) and **took over while driving** (`replaced while driving: the whole route is 4490 km`); 37 spoken prompts; no crash in 600 s |
| 49 national trips (`us_sanity.py`, engine after #373) | 48 routed, 1 correctly "no connection" (Alaska to Hawaii), 0 errors; 4 flagged (3 detours, 1 forward/back asymmetry), all confirmed the same with a wide corridor, so not engine faults. Same trips and flags as before #373 |

**Not covered:** main moved on after this run (#376 toll-road names and town-table check, #377 new app icon, #378 docs); the app with those three was not built or run here.

No blocker found: no crash, no wrong or unsafe direction seen, every trip planned and finished.

## Later list (not done, no PRs)
- The 49-trip harness's largest engine peak is 1,975 MB (1,725 MB before #373, no long-trip thinning in that harness); the app's own settings were 629 MB on the 24 long trips in the first pass. Worth a look when memory is next measured.
- The one-stop drive ended with `ARRIVAL side=none` (the destination was 5 m from the road line); the side of the street is only told when the point is off the road.
- Not run this time: Debug, all 14 packages in Release, the 24 long trips, the free-drive replay, repeat New York starts, the Search "durham" speed test (it failed only under very high load in the first pass; before #356 it was as slow, so it is load), the refused-rest drive (done once on `f484d85` with #375's fixture, screenshots below), the toll route to arrival (first pass: routed and drove 420 s, arrival not reached).
- First pass on `51e35cb` (Debug and Release builds, UI 20 of 20 both, 24 of 24 long trips the same as a reference, 25 option trips routed, toll route, free drive, Milwaukee to Grand Rapids with and without ferries): all passed, kept in git history of this file.
- Nothing has run on a real iPhone: GPS, the speaker, mobile data. See `iphone-first-drive.md`.

## Refused rest of the trip, driven once on `f484d85`
With `-cellRefuseFile` (#375): panel "Only the first 40 mi of the trip are planned. The rest could not be planned yet; trying again further on.", retries after 30, 60 and 120 s, then the whole route (4,467 km) took over while driving.
![first refusal](img/nav26-refused-1.png) ![after three](img/nav26-refused-2.png) ![whole route in](img/nav26-refused-3.png)
