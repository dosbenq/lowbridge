# NAV-14: trip persistence and resume (US-28), voice settings (US-26)

Branch `story/NAV-14`. Voice stayed muted in every run (`voiceMuted` persisted on the test simulator; no sample was played).
The Mac was under very heavy load (load average 650-900) during builds and runs, so the wall times below are inflated.

## US-28: what changed
| Where | Change |
|---|---|
| `LowbridgeGuidance/TripResume.swift` (new) | `SavedTrip` (route as driven, destination, stops ahead, stops reached), `SavedPosition`, `ResumePolicy` (what to offer, drop or recalculate), `SaveThrottle`, `TripFiles` (atomic JSON files) |
| `RouteTracker.seek(near:)`, `MatchedRouteTracker.seekOnFirstFix` | a new tracker starts at the route's beginning and only looks 600 m ahead; a resumed trip places the car anywhere on the route at its first fix |
| `TripResume.swift` (app, new) | saves while guiding, offers "Resume navigation" at launch, restores and starts guidance |
| `Routing.swift` | 4 thin call sites (`note` in `fix` and `startNavigation`, `clear` in `stopNavigation`) and `resumeTrip` (12 lines) |
| `LowbridgeApp.swift` | the offer in the bottom stack and `checkAtLaunch` |

Behaviour: the route file is written when the route changes (start, each reroute); a 100-byte position file at most every 5 s. Both are
removed on End and on arrival. Files live in Application Support, excluded from backup, never sent anywhere.
Policy (unit tested): a last fix older than 2 h, or fewer than 40 m remaining, is dropped; within 500 m of the saved line the saved route is
restored as it was; farther away, or a route planned on joined graph cells (their edge ids are not loaded after a relaunch), it is calculated
again from the current position.

## US-28 measurements (iOS 27.2 simulator, Debug, loaded Mac)
Route: Durham to Raleigh, 40 180 m, 19 maneuvers, in-app simulator drive at 4x (`-simDrive 1 -simSpeed 4`), killed with `simctl terminate`
mid-drive, relaunched with the car placed at the last saved position with `simctl location`.

| Check | Result |
|---|---|
| Trip file written | at 15:05:01, 6 s after launch (first fix), 91 KB |
| Position file | rewritten about every 5 s while guiding |
| Offer shown after relaunch | +284 ms to +1128 ms after `didFinishLaunching` (4 launches); screenshot shows "Resume navigation" and "Not now" over the map |
| Guidance running again | +5986 ms to +7053 ms after launch (the 3 launches with `-resumeAuto`), of which about 5.3 s is the map engine's snap-index build (logged "snap index 5315 ms"), which the app does on every launch |
| Same route | restored=1, distance 40 180 m before and after (40179.9 m in the file), no reroute |
| Progress after resume | remaining 35 776.088 m at the saved position before the kill, 35 776.088 m after the resume (the first resume build, without the tracker seek, showed 39 550 m: the tracker started at the route's start; fixed, test added) |

"Within 10 s of relaunch" is met in all 3 auto-resumed launches, on a loaded Mac. Those used `-resumeAuto YES` (the same `resume` code path the
button calls). The Resume button itself was not tapped in the simulator: the simulator control tool was not authorised for this device in
this session; the offer's screenshot is from the real button's view. The system location prompt also appeared in the screenshots (the
simulator's privacy grant did not suppress it), but fixes reached the app anyway (position file shows them).

Not done: a real phone call or memory-pressure eviction (the saved state is the same as for a kill; not exercised separately);
CarPlay does not show the offer; no auto-resume without a tap (a driver restarting in the car must tap once; a setting for that is not built).

## US-26: what changed
| Where | Change |
|---|---|
| `LowbridgeGuidance/VoiceSettings.swift` (new) | `VoiceSettings` (volume 0.3-1.0, voice id, mute on calls, alerts only, units auto/miles/km; `UserDefaults` store), `MetricSpeech` ("800 meters", "2 kilometers"), `VoiceChoice` (English voices best first, download hint) |
| `VoicePrompts.swift` | `VoicePrompter.metric` and `.alertsOnly`; `VoicePrompt.text(... metric:)` (default false: unchanged output) |
| `VoiceGuide.swift` | one `utterance()` helper (volume and chosen voice), `settings` saved on change, call mute honoured by `mayPlay`, `preview()` |
| `VoiceSettingsView.swift` (new) | About > Voice: voice picker with quality labels and the "download premium voices in Settings > Accessibility > Spoken Content > Voices" hint, volume slider, alerts only, distances, mute during calls, "Plays on" (speaker, Bluetooth name, CarPlay), sample button (honours the mute switch) |
| `RoadWarningChip.swift` | spoken road warnings follow the same units setting (one line) |

Volume is the utterance volume relative to the phone's media volume, never above it. Alerts only speaks road warnings and arrival, not turns.

## US-26 evidence
Unit tests (`VoiceSettingsTests`, 7): defaults, save and load round trip through `UserDefaults`, volume clamp, units, metric wording, prompter
units and alerts-only (arrival stays audible), voice list order. `swift test` result below.
Not shown in the simulator: the About > Voice screen was not opened (no UI control access this session), so there is no screenshot of it and
persistence is evidenced by the unit round trip only. Not tested with Bluetooth or CarPlay audio (no device): the "Plays on" row reads
`AVAudioSession.currentRoute` and nothing else about routing was changed. "Speaker" in the done-when is covered by that read-only row; there is no
forced-speaker option (iOS only allows overriding to the speaker in a record-capable category, which a navigation app does not need).
"Mute during calls" off lets a prompt try to play during an interruption; its effect on a real call is untested.
No language choice other than English voices; no Siri/music-mixing option beyond the ducking NAV-9 set.

## UI tests (NAV-13's target, `app/scripts/ui_tests.sh`)
`ResumeAndVoiceTests`, run on the tree merged with main after the Routing.swift split (this also builds the app for the simulator): both pass.
| Test | Result |
|---|---|
| `testResumeNavigationAfterKill`: drive, `app.terminate()`, relaunch with no route arguments, tap "Resume navigation", guidance is back, End clears the saved trip (no offer after another relaunch) | passed, 112 s |
| `testVoiceSettingPersistsAfterRelaunch`: About > Voice, switch "Alerts only" on, kill, relaunch, still on, switch back | passed, 63 s |
This supersedes the earlier statements above that the Resume button and About > Voice were not exercised.
While writing it a real problem showed: About took over 60 s to open because the Voice section listed the phone's speech voices on the main thread at every view update; it now loads them once off the main thread.

## Tests
`swift test` in `app/Guidance` after merging main: 212 tests, 4 skipped, 0 failures.
