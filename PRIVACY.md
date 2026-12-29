# Lowbridge privacy

Short version: your exact location stays on your device; the weather forecast asks about rounded places along your route ("Outbound network calls", item 4). Lowbridge has no accounts, no analytics, no advertising and no crash reporting. Maps, search and routing run from data stored on the device (downloaded regions, or pieces kept after they were first fetched), so the app works with no connection where it has the data.

This describes the app as built today. If a later version changes any of it, this file changes in the same pull request.

## What is stored on your device

| What | Where | Notes |
| --- | --- | --- |
| Saved places: recents, home, work, favourites | `Application Support/places.json` | Not synced, and marked to be left out of iCloud and computer backups, so it is not copied off the device. The cost: if you restore a new phone from a backup, saved places start empty. "Clear saved places" in About removes them. |
| The spot where you parked, saved when the car's audio (CarPlay, Bluetooth or USB) disconnects near your destination while the car is standing, when you tap "Remember where I parked" on the arrival card, or when you tap "Walk to" your destination after driving to a space picked from the Parking list: its position, the time, and the name of the destination you were driving to. To tell the car from other audio, the app keeps the names of the outputs you drove with in memory until it closes; they are not saved | `Application Support/parked-car.json` | One spot; saving another replaces it. Not synced, never uploaded, and marked to be left out of iCloud and computer backups. "Forget" on the Your car row, and "Clear saved places" in About, delete it. |
| Road reports you make: kind, where the car was, its heading and when | `Application Support/road-reports.json` | Kept until sent to the report server, or until they expire (30 minutes to 8 hours by kind) when there is none. Left out of iCloud and computer backups; About > Road reports deletes them. |
| Learned turns: counts of the turns you took at junctions (road ids and compass directions, no coordinates, times or trips) | `Application Support/driving-history.json` | Used on the device to predict which way you usually go, to plan your usual way first when it is only a few minutes slower than the fastest ("Prefer my usual roads" in Settings), and to give fewer and shorter spoken directions at junctions you have driven the same way many times (Settings > Voice > "Say less on roads you know"). Not synced, never uploaded, and marked to be left out of iCloud and computer backups; a restored phone starts without it. "Clear learned turns" in Settings deletes it. |
| Drive history (on unless you turn it off, Your drives > Save my drives): for each drive you make while following a route or in free drive, when it started and ended, distance, time, time slow or stopped, top speed, time over the posted limit, longer stops (place and time), the line you drove, a name or address for each end, and what you say it was for | `Application Support/drives/` | Kept on the device until you delete it. Not synced, never uploaded, and marked to be left out of iCloud and computer backups; a restored phone starts without it. Delete one drive or all of them in Your drives. It leaves the phone only if you share the spreadsheet. |
| Fuel numbers, only if you type them in Your drives (miles per gallon, price per gallon) | the app's preferences (`UserDefaults`) | Used only to show an estimated fuel cost. Included in your own backup like other settings; they hold no location. |
| Motion recordings (only if you start one): the phone's motion sensors and GPS fixes during a drive, with your positions unless you turn "Include positions" off, and the lane changes you tapped | `Application Support/motion-logs/` | For testing lane-change detection (Settings > Advanced > Lane testing > Motion recording). Off by default. Not synced, never uploaded, left out of iCloud and computer backups, and not visible in the Files app. A recording leaves the phone only if you tap its share button. Delete one with a swipe, or all with "Delete all recordings". |
| Settings: vehicle profile, avoid options, voice mute, map look, active region, region manifest URL, live traffic on or off, and whether you have seen the welcome screens (a number) | the app's preferences (`UserDefaults`) | Plain settings. The vehicle profile (height, weight and so on) is used only to choose a route on the device. These are **included** in your own iCloud or computer backup if you have one (iOS does not let an app leave them out); they hold no location. |
| When your current stretch of driving began, when the app last saw the car moving, and when it last reminded you to take a break (times only, no places) | App preferences | Overwritten as you drive; turning off Settings > Voice > Break reminders stops the reminders. |
| Downloaded or copied map data: road graph, search index, map tiles, terrain tiles | `Documents`, and `Documents/regions/<id>` for downloaded regions | Downloaded regions are left out of backups, since they can be downloaded again; deleting a region in Settings > Regions frees it. Files you copy into `Documents` yourself during development are not excluded. |
| TomTom API key, only if you enter one (Settings > Live traffic) | the iOS Keychain, this device only | Never synced or included in another device's backup; "Remove key" deletes it. |
| Map style and credits, fonts, symbols | inside the app, plus a generated style file in `Caches` | Local files only. |

Your position comes from iOS Location Services while the app is in use. It is used on the device to show you on the map, start routes and follow guidance. The position itself is never sent anywhere, except rounded to about 7 miles for the weather forecast ("Outbound network calls", item 4). The app writes positions to disk only in the trip it keeps so a drive can be resumed, the drive history (the line of each drive, while "Save my drives" is on), a motion recording that you start yourself, the one saved parking spot (saved by itself when the car's audio disconnects near your destination, or with "Remember where I parked" or "Walk to") and the police spots you save. All of them stay on the device unless you share them. While you follow a route, the app also notes which road you took at each junction and keeps only a count per junction (the learned turns in the table above), so it can predict your usual turns, prefer your usual roads and say less where you know the way; that count holds no coordinates, times or trips (the drive history, a separate file, does). The road ids are OpenStreetMap's, so the counts apply wherever the roads come from, a downloaded region or pieces fetched for a trip. Routes and searches are computed on the device, so what you type is not sent to anyone. What leaves about where you drive is the map area a missing piece of data belongs to ("Outbound network calls", item 1) and, for the weather, rounded places along the route (item 4).

## Voice trip planner (microphone and speech recognition)

Only when you tap the microphone button. iOS asks for two permissions the first time, "Microphone" and "Speech Recognition", and the app listens only while the Listening card is showing (until you tap Done, or about 1.6 seconds after you stop talking, or 20 seconds at most). Speech is turned into text **on the iPhone** (the app asks iOS for on-device recognition only and does not listen at all if the iPhone cannot do that for the language), and the text is read into a trip by Apple's on-device model. No audio and no text is sent to Lowbridge or to anyone else, and none is stored: the sentence is kept in memory while its card is on screen. If the on-device model or on-device recognition is not available, the app says so and you type the trip instead. A spoken read-back of the plan uses the voice prompts' on-device voice and follows the voice mute.

## Road reports

When you report police, a crash, a hazard, a closed road or construction (by voice, Siri or a tap), and a report server is set up, the app sends it the kind, the place, your heading and how many seconds ago you saw it. To show other drivers' reports it asks for the map squares (about 7 miles across) around you and along the next 25 miles of your route, about every 90 seconds while you drive. "Still there?" answers send yes or no for one report. No name, account or device identifier is sent. The server (Cloudflare) sees your IP address with each request, stores none of it (only a scrambled form that stops one sender voting twice, deleted with the report), and keeps no request logs. Reports are deleted after they expire. With no server set up, nothing is sent.

Voice reports and answers are recognised on the iPhone; no audio leaves it. The microphone opens for a few seconds only: after you tap Report, or after the app asks "Still there?" (you can turn that off under About > Road reports).

## Siri and Shortcuts

"Drive home", "drive to work", "drive to <saved place>", "stop navigation" and "report police" (or a crash, hazard, closed road or construction) work through iOS's App Shortcuts. So that Siri can recognise them, the app gives iOS the names of your Home, Work and favourite places (not their positions, and not your recents). What you say to Siri is handled by Apple under your Siri settings; the app receives only which command it was and which saved place. Turn Siri off for Lowbridge in Settings > Apps > Lowbridge if you do not want this.

## Diagnostics (crashes and performance)

The app has no crash-reporting or analytics library. Apple shows the developer crashes and hangs of people who allow "Share With App Developers" in Settings > Privacy & Security > Analytics & Improvements (Xcode Organizer); that is Apple's channel, not ours. On the iPhone the app keeps Apple's MetricKit summaries (a day of performance metrics and any crash, hang or CPU diagnostics, as files in the app's folder, at most 30) and a few counters (launches, routes planned, guidance started, reroutes, arrivals). Settings > Advanced > Send diagnostics shows them with the app, iOS and device model versions as plain text you can read, and a share button; nothing is sent unless you pick a destination in the share sheet. The text holds no location, place, search or route. Settings > Advanced > Delete diagnostics removes the files and counters.

## What is never collected

- No location history, search history, drive history or learned turns leave the device, and no route: only the rounded places along it that the weather forecast is asked about (item 4).
- No account, email, phone number, device identifier or advertising identifier.
- No analytics, telemetry or crash reporting libraries.
- No third-party SDK that makes its own network calls. The map renderer reads local files only.

## Outbound network calls

Nothing below carries an account, a device or advertising identifier, your exact position or destination, or what you searched for. Search text is matched on the device.

1. **Map, road-graph and search data from our own host (a Cloudflare R2 bucket).** The app first uses what is already on the device (downloaded regions, then pieces it kept from earlier) and only then asks for the missing piece: map tiles for the part of the map on screen, road-graph cells for the area a route needs, and search index shards for the area searched (also used to put an address on the two ends of a saved drive). Walking data for an area is asked for the same way when you plan a walk there, and when the app lists street parking near a destination. With break reminders on, the search pieces for the exits ahead are also asked for when a reminder is due. The request is an ordinary web request for a file name that encodes a map area (a tile or cell number, or a shard name), so the host can see that area and, as any web server does, your IP address and the app's user agent. We do not build user profiles from it, and the files are public. The pieces kept from earlier live in a cache with a size limit you can change, with a Clear button (About, Map cache). With no connection the app uses what is stored.
2. **Region downloads.** If you enter a region manifest URL under Settings > Regions, the app fetches that manifest when you open the Regions screen or pull to refresh, and downloads the region files it lists when you tap Download. There is no manifest URL by default. These requests contain no location, only what any web request carries (your IP address and the app's user agent), so the server you point it at can see that. Plain `http` is allowed only for local-network addresses (for development); everything else must be `https`.
3. **Live traffic (off without a key).** Only if you save your own TomTom API key under Settings > Live traffic (none by default) and leave "Use live traffic" on. When you ask for a route, the app requests TomTom traffic flow tiles (zoom 12 map squares, about 8 km across) covering the first 40 minutes of that route, at most 40 per route; a reroute reuses them. Each request carries the tile's coordinates and your key (in a header), not your position, destination or any identifier; TomTom sees your IP address and which map squares you asked for. The tiles are kept in memory only, for no longer than TomTom's Cache-Control allows (about a minute), matched to the road graph on the device and dropped; nothing from TomTom is written to disk or kept as history. The key is stored in this device's Keychain (not synced, not in other devices' backups); "Remove key" deletes it. With no key, live traffic off or no connection, routes use typical speeds and nothing is sent. TomTom's own privacy terms apply to those requests. The app does not ship a TomTom key.
4. **Weather along the route (on unless you turn it off, Settings > Weather ahead).** When a route is on screen, and every few minutes while you follow one, the app asks the US National Weather Service (`api.weather.gov`) for the forecast and any warnings at up to 16 places along the route within the next 12 hours of driving, including near its start and end. Each place is rounded to a tenth of a degree (about 7 miles) before it is sent; the request carries the app's name and nothing about you. The service sees those rounded places, which together trace the route roughly, and your IP address. Answers are kept in memory only. With the setting off nothing is sent. The low-sun warning is worked out on the device from the time and place, and sends nothing. The weather service's own privacy terms apply.
5. **Links you tap.** The credit links in About and the map's credits open OpenStreetMap, Overture Maps, Protomaps, TomTom and this policy in Safari. Nothing is sent until you tap, and then Safari's own rules apply.

The audit that checks this list against the code is in `results/m6/LB-056.md`; it predates items 1, 3 and 4, and re-running it against the current code is a follow-up.

## App Store privacy answers

For App Store Connect's "App Privacy" questions: no data is collected for tracking and the app has no third-party SDK that collects data (the privacy manifest in the app, `PrivacyInfo.xcprivacy`, declares no tracking and no collected data types). Location, speech and saved places are processed on the device and not sent to us. Whether the map-area requests in item 1 count as collected "coarse location" depends on whether the hosting provider's access logs are kept; the owner decides that before submission (see `results/nav/NAV-10.md`).

## Safety

Routes are a best effort from map data that can be wrong or out of date. Follow road signs and your own judgement, set your destination before you drive, and do not use Lowbridge for emergency navigation.

## Map data

- **OpenStreetMap** road and place data (Open Database License), turned into the road graph and search index.
- **Protomaps** basemap tiles, built from OpenStreetMap, stored as a PMTiles file.
- **AWS Terrain Tiles** (USGS 3DEP, SRTM, GMTED2010, NOAA ETOPO1) for the optional Terrain look.

- **Overture Maps Foundation** places (CDLA-Permissive-2.0, including Foursquare and AllThePlaces records) for search; their licence texts are in the app under Settings > About Lowbridge > Licences and credits.
- **TomTom** live traffic, only with your own key, shown with attribution and not stored.

All of it is prepared ahead of time and served from our own host or a downloaded region. The app never contacts OpenStreetMap, Overture, Protomaps or AWS to fetch map data while you use it.

## Questions

Open an issue at https://github.com/dosbenq/lowbridge/issues. This is a plain-language statement, not legal advice.
