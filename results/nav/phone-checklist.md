# Everything that needs Aditya's iPhone (one sitting, about 2.5 hours plus the 1-hour battery drive)

Sources: `results/nav/NAV-9.md` (background guidance), `NAV-5.md` (offline), `NAV-10.md` (onboarding, release). Nothing here can be
shown in the simulator. Tick each line; write the result next to it ("ok", or what you saw). If a step fails, note the time and
the Console lines (filter `NAVBG`, `NAVAUDIO`, `VOICE`).

## FIRST PASS (no car needed: desk or a short walk; movement comes from the in-app simulated drive)
In the app: About > Simulated drive (set speed 1x or 2x) drives the planned route with fake fixes. It cannot show a real GPS indicator, so the walk (step 12b) covers real location.
- Steps 6-7: onboarding and the location prompt (first launch).
- Steps 11-12: lock-screen test: plan a 20+ min route, start navigation, start **Simulated drive**, lock the phone (side button), leave it on the desk, voice **unmuted**. Unlock after 20 min: the puck and next turn are right, and you heard prompts with the screen off.
- Step 12b (walk): turn on **Free drive** and walk 10 minutes with the phone locked in your pocket: the blue location indicator shows and guidance does not stop.
- Step 13: reroute while locked (Simulated drive, use the "miss turn" control, then lock).
- Steps 15-17: music ducking, a call (have someone call you) and Siri during the simulated drive.
- Steps 20-22: save a trip on Wi-Fi, then Airplane Mode (Wi-Fi off too), start navigation with the simulated drive; guidance and a missed-turn reroute continue.
- Steps 9-10: offline maps screens tapped through, save a trip.
- Step 25: battery and heat: 1 hour of locked simulated drive, not charging, note % and temperature.
- Step 36: PinchBench `-bench`, NAV-11 branch vs main (no stall over 250 ms, z16 to z8).

Everything else is **Optional**: steps 1-5 are prep, and 8, 14, 18-19, 23-24, 26-35 are optional. Step 37 (real-drive guidance wording and the EST. badge) and any step that needs a moving vehicle (real-drive versions of 11-13, 22) are **Optional, only if you happen to be in a car**.

## A. Before you leave the desk (15 min)
1. Install a **Release or Debug build** on the iPhone (`scripts/release/archive.sh --team <your team>` for Release, or run from Xcode).
2. Delete any older Lowbridge first, so onboarding shows (step 3).
3. Settings > Battery: Low Power Mode **off**. Charge to 100 %. Note the percent.
4. Plan the route you will drive for section C (20+ min, with a few turns and a highway part). Have a car mount, a charger you can unplug, and headphones or the car Bluetooth.
5. Open Console.app on the Mac with the iPhone selected, filter `NAVBG`.

## B. First launch (5 min, indoors)
6. Launch. Expect: welcome screen, then the "why we ask for location" screen, then **iOS's own prompt**. Check the wording reads right on the real device.
7. Choose **Allow While Using App**. Then the safety screen, then "I understand", then the map. Relaunch: no onboarding again.
8. Deny test later (step 33). Do not deny now.
9. About > Offline maps: tap through every screen: saved areas list, "Save an area" (pick one metro, see the size shown **before** download), "Download on Wi-Fi only" toggle, map and road cache steppers, "Clear". Save one small area on Wi-Fi and watch progress, pause and resume it, then delete it. Expect no crash, sizes that add up, and the list to survive a relaunch.
10. Plan a trip of about 100 km, tap **Save this trip** (Wi-Fi). Expect the size shown first, progress, then "Roads for the rest of this trip are on your phone".

## C. Drive 1: lock-screen guidance (NAV-9 plan, 20+ min, voice **unmuted**)
11. Start navigation on the route from step 4. Lock the iPhone (side button). Put it in the cup holder or mount.
12. Expect: the blue location indicator at the top of the status area; a spoken prompt at each turn with the screen off. Unlock after 20 min: the puck is where the car is, and the next turn is correct.
13. **Reroute while locked:** take one wrong turn on purpose while still locked. Expect "off route", a new route, and prompts for it without unlocking.
14. **App switch:** open Messages for about 5 minutes mid-route. Expect the same behaviour as the lock test.
15. **Music and podcast:** start Apple Music, then (another leg) a podcast, with navigation running. Expect music ducks during each prompt and returns; the podcast pauses for the prompt and resumes.
16. **Phone call:** have someone call you (or call yourself from another phone). Expect no prompt spoken during the call, prompts again after hang-up, no restart of guidance.
17. **Siri:** "Hey Siri, what time is it" mid-route. Expect the prompt not to talk over Siri; guidance continues.
18. **Headphones / Bluetooth:** unplug wired or switch off Bluetooth in the middle of a prompt. Expect the prompt stops, no crash, the next one plays on the phone speaker.
19. **Alarm or timer** (set one for 1 min): same expectation as the call.

## D. Drive 2: offline (NAV-5, with the trip from step 10 or any route with a rural part)
20. Start navigation. Put the phone in **Airplane Mode** (turn Wi-Fi off too) roughly halfway through.
21. Expect: the offline chip on the map; "No signal. Roads are on your phone for the next N km."; guidance, prompts and the puck keep going; map tiles stay drawn on the saved corridor.
22. Take a wrong turn (still offline). Expect a reroute from phone data, within a few seconds, or the message "reroute needs roads" if you have left the saved/prefetched part. Note which.
23. Turn the connection back on: no restart needed, the offline chip clears.
24. Try search while offline: note what it says (known gap: no new message).

## E. Battery and heat (one hour of locked guidance, part of drive 2 or its own)
25. Start from the percent you noted. Lock the phone for 1 hour of guidance, brightness irrelevant, mounted and **not charging**. Record: start %, end %, percent per hour, and whether "iPhone needs to cool down" ever appeared (that is a failure; warm is fine).

## F. Permission and edge cases (10 min, parked)
26. Settings > Lowbridge > Location > **Never**, then start navigation: expect no crash and no blue indicator (known limit: no guidance fixes at all). Put it back to While Using.
27. Settings > Lowbridge > Location > turn **Precise Location** off, drive 2 min: note what guidance does (not tested at all).
28. Kill the app from the switcher in the middle of a route, reopen: note what happens (trip resume, US-28, is **not built**; expect to start again).
29. Low storage or low cache: About > Offline maps > Clear, then plan a trip with a connection: it should work.

## G. Release items only you can do (see `NAV-10.md`, table of 19 items)
30. Confirm the export-compliance answer (`ITSAppUsesNonExemptEncryption` = NO).
31. Decide the privacy policy URL and the App Privacy label (Coarse Location for R2 requests: depends on whether Cloudflare logs are kept).
32. Apple Developer team id, certificate, App ID; then `scripts/release/archive.sh --team <id> --upload` for TestFlight.
33. CarPlay: request the `com.apple.developer.carplay-maps` entitlement (issue #8). **Later**, once granted: build with `--carplay`, plug into the car or open the CarPlay simulator on the Mac, check the map, search, the route preview, turn cards and voice. Not testable before the entitlement.
34. Decide whether the Debug-only controls (fps button, Debug and Simulated drive sections) stay in Release.
35. App Store listing: screenshots, description, keywords, support URL, age rating, category.

## H. Owed from other PRs (concise)
36. **Pinch performance (PR 337, NAV-11):** on the iPhone 15 Pro run `-bench` (PinchBench) on the NAV-11 map-style branch and on main. Gate: no stall over 250 ms on a pinch from z16 to z8 (about 25 new layers). Record the worst stall for each build.
37. **Speed badge and wording (PR 335, NAV-6):** on a real drive confirm by eye and ear that the speed badge shows the "EST." look when the limit is estimated, and that prompts are worded right ("Bear right", "California 110").

## What to send back
Per step: ok / not ok and one line. For steps 12, 13, 21, 22 and 25 also the time, and for 25 the percent per hour.
