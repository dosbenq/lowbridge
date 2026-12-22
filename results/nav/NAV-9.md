# NAV-9: navigation keeps going when the screen locks (US-01)

Branch `story/NAV-9`. Voice stayed muted in every run (`-voiceMuted YES`; the persisted setting was not changed), so the spoken-prompt
evidence is the `VOICE ... muted=1` log line, which is printed at the same point the utterance would start.

## What changed
| Where | Change |
|---|---|
| `CarPlay-Info.plist` | `UIBackgroundModes`: `audio`, `location` (one hunk; no project-file build-setting edits) |
| `NavBackground.swift` (new, in the project file) | `NavBackground`: own `CLLocationManager`, runs from `startNavigation` / free drive to stop; `allowsBackgroundLocationUpdates`, `pausesLocationUpdatesAutomatically = false`, `showsBackgroundLocationIndicator`, `.automotiveNavigation`, best-for-navigation, no distance filter. Fixes from it and from MapLibre's puck go through one `deliver` with a de-duplicator. A `beginBackgroundTask` wraps each reroute. `NavAudio`: one audio-session setup for all prompts and the interruption, route-loss and media-reset handling |
| `VoiceGuide.swift` | four copies of the session setup replaced by `NavAudio.activate()`; a prompt is dropped (not queued) during an interruption |
| `Routing.swift` | 5 one-line calls: `sync` at start/stop of navigation and free drive, reroute task assertion and count |
| `LowbridgeApp.swift` | `onLocation` goes through `NavBackground.deliver` |
| `LowbridgeGuidance/BackgroundNavigation.swift` | pure decisions: `BackgroundLocationPolicy`, `FixDeduper`, `PromptInterruptGate`, `PromptAudioSession`, `BackgroundDriveLog` (10 unit tests) |

## Decisions
- **Permission stays When In Use.** With the `location` background mode, updates keep coming after the app was in front when guidance started, and the blue indicator shows. Always is never requested (`shouldRequestAlways` is false, tested). Cost: if the driver denies location, guidance has no background fixes; nothing is requested again.
- **Audio session:** category `playback`, mode `voicePrompt` (Apple's spoken-audio mode for turn-by-turn; kept from before rather than `spokenAudio`), options `duckOthers` + `interruptSpokenAudioAndMixWithOthers` (music is lowered, a podcast is paused and resumed). Deactivate with `notifyOthersOnDeactivation`.
- **Interruptions:** a call, Siri or alarm cuts the prompt being spoken and prompts are dropped until it ends (a late "turn left" is worse than silence); a lost output (headphones or car Bluetooth off) cuts the prompt; media-services reset reconfigures the session.
- **Why a second location source:** MapLibre's manager is the puck's and is not a background fix source; `NavBackground` is the dedicated one. Both report while the app is in front; `FixDeduper` drops a fix within 50 ms of, or older than, the last one taken.
- **Network and timers:** reroutes are `Task`s on the main actor and the process runs because of the location mode; a reroute that starts just before the app leaves the front holds a background-task assertion. Region downloads already use a background `URLSession`. Cell/graph fetches for a reroute use the foreground session and run while the process is alive; if the process is suspended (location off) they fail and retry as today, not a new case.
- **Out of scope:** Live Activity / lock-screen widget (US-36); trip persistence and resume (US-28) is **not done**.

## Measurements (iOS 27.2 simulator, Debug build, Mac under very heavy load: load average 550+ during the runs)
Screen locked with the simulator's lock button; app state 2 (background) in every `NAVBG` line below.

| Run | Setup | Result |
|---|---|---|
| A. 20-minute locked drive | `-route` Durham to Raleigh, `-simDrive 1 -simSpeed 1` (in-app route simulator), locked 12:48:16, read 13:08:58 (20 min 42 s) | process alive and guiding the whole time; 19 spoken-prompt calls after the lock (prompts counter 5 at lock, 24 at 20 min), prompts from step to step on I-40 / NC-147 to Wade Avenue, 1 reroute (at the lock), no crash; the `NAVBG` line printed every 60 s all 20 times |
| B. Reroute while locked | same route, `-simSpeed 8 -simMiss 9`, locked 13:09:28 | missed turn and reroute at 13:11-13:12, app state 2: `REROUTE reroute 1435 ms (engine 770 ms)`, prompts 16 -> 30 across the reroute (the new route starts with nothing spoken, then speaks) |
| C. Real location in background | no simulator drive; `simctl location start` plays `durham-drive.gpx` (15 m/s) while locked | `fixes=46 background=45` after 1 min, `fixes=106 background=105` after 2 min through `NavBackground`; prompts continued (turn prompts, merge on NC-147, exit 3); longest gap 19.8 s (the start of the scenario after the static location, not a stall) |

CPU of the app process in run A (Debug, under load): 48.9 s at 17 min 46 s to 51.3 s at 22 min 57 s of wall time = 0.75 % of one core while locked, memory 62 -> 96 MB over the run (single run; not a leak finding either way).

Caveat on run A/B: the in-app simulator feeds `RouteModel.fix` directly, so `NAVBG fixes=` stays 1 there; those runs show the process, timers, reroutes and prompts continuing while locked. Run C shows real location fixes reaching guidance in the background. The two together are the evidence; the simulator cannot show the blue indicator, an audible prompt, a call, or battery.

Tests: `swift test` in `app/Guidance` passes (includes 10 new tests in `BackgroundNavigationTests`); `xcodebuild` Debug for the simulator builds.

## Battery and thermal notes
Not measured on a phone, no number is claimed. What drives the cost: GPS at best-for-navigation accuracy with no distance filter (1 Hz) is the largest, constant while guidance runs; the screen is off when locked, which is the saving; the matcher and tracker cost 0.06 ms per fix in lane-feed measurements (see `LANE_FEED_COST` lines) and are not a battery issue. Mitigations in place: location stops completely when navigation and free drive are off (`sync` stops updates and clears the indicator); `pausesLocationUpdatesAutomatically = false` is deliberate (guidance must not stop at a red light). Possible later savings if the device test shows a problem: lower `desiredAccuracy` to `kCLLocationAccuracyBest` on long straight highway legs, and a distance filter above 5 m at steady speed.

## Test plan for Aditya (device; cannot be done in the simulator)
Prep: install a build on the iPhone, allow location **While Using**, leave the voice **unmuted** for these steps only, headphones or the car speakers on.
1. **Lock test (20 min):** plan a route of 20+ min, start navigation, lock the iPhone (side button), put it in a cup holder. Expect: the blue location pill/bar is shown at the top of the lock screen's status area, a prompt is spoken at each turn with the screen off. Unlock after 20 min: the map is where the car is, the next turn is right.
2. **Reroute while locked:** take a wrong turn on purpose while locked. Expect "off route", a new route, and prompts for it, without unlocking.
3. **Music and podcast:** play Apple Music, then a podcast, start navigation. Expect music ducks during each prompt and returns; the podcast pauses for the prompt and resumes.
4. **Call:** call the phone during guidance; answer, hang up. Expect no prompt during the call and prompts again after, with no restart.
5. **Siri:** "Hey Siri, what time is it" mid-route. Expect the prompt not to talk over Siri; guidance continues.
6. **Headphones:** unplug wired or switch off Bluetooth mid-prompt: the prompt stops, no crash; the next prompt plays on the phone speaker.
7. **App switch:** go to Messages for 5 minutes. Expect the same as the lock test.
8. **Battery:** note the battery % and Low Power Mode (off), do 1 hour of locked guidance with brightness irrelevant, note % at the end, and temperature (warm is fine; "iPhone needs to cool down" is a failure). Record the percent per hour.
9. **Denied/limited:** Settings > Lowbridge > Location > Never, then navigate: no crash, no blue pill (known limit: no guidance fixes at all).
Watch with Console on the Mac: filter `NAVBG`, `NAVAUDIO`, `VOICE`; a line per minute with `state=2` while locked.

## Not done
- US-28 trip persistence and resume.
- No physical-device run (lock, audio, call, battery are for Aditya, plan above); no measured battery per hour.
- No GitHub issue exists for this story, so the PR has no "Closes" line (see PR).
- Release build not done (the Mac was too loaded to finish it; a Debug build was used).
- Live Activity / lock-screen guidance (out of scope).
