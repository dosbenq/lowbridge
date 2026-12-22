<!-- claude-projects-attribution: {"github_login":"dosbenq"} -->
_Requested by **Aditya** · [project thread](https://claude.ai/code/project/chan_0133Q1MsRbkvzimXoTxexWm7?thread=cmsg_0133Q1MsRbkvzimXoTxexWm7YPH7rKacLQqn2tVJr7Yqx6)_

## NAV-14: trip resume after kill (US-28) and voice settings (US-26)

- **Resume:** the active route, destination and stops ahead are saved while guiding (route file on change, 100-byte position file every 5 s, cleared on End and arrival). After a kill or crash the app offers "Resume navigation", restores the same route and puts the car on it mid-route (new `RouteTracker.seek`). Policy (tested): older than 2 h or arrived is dropped; far from the line or a cell route is recalculated.
- **Voice:** About > Voice: voice picker (quality labels, premium download hint), guidance volume, alerts only, distances (auto/miles/km, also in spoken road warnings), mute during calls, current output shown. All saved.
- Logic is in new files (`TripResume.swift`, `VoiceSettings.swift`, app `TripResume.swift`, `VoiceSettingsView.swift`); `Routing.swift` gets 4 call sites and `resumeTrip`.

Simulator evidence (kill mid-drive, relaunch): offer after 0.3-1.1 s, guidance running again after 6.0-7.1 s (about 5.3 s is the engine's snap index), same 40 180 m route, remaining distance identical before and after. Numbers and what is not done (Resume button not tapped by the tool, About > Voice not opened in the simulator, no Bluetooth/CarPlay/real call test, no CarPlay offer) are in `results/nav/NAV-14.md`.

After the final rebase onto origin/main: `swift test` in `app/Guidance`: 212 tests, 4 skipped, 0 failures. App build for the simulator: BUILD_RESULT_PLACEHOLDER. Voice stayed muted in all runs.

🤖 Generated with [Claude Code](https://claude.com/claude-code)
