# US navigation: what makes it good, and what Lowbridge is missing

Written 2026-12-22 from the code on `main` at `1a8ad12` (PR #328), not from the docs. Where a doc and the code disagree, the code
won. Scope: United States only, navigation first. The road-trip planner (PL-*) is paused and sits on top of this later.

How to read it:

- **Part 1** is the quality bar: what separates a navigation app people trust from one they delete.
- **Part 2** is the truth table: what is really wired into the app today.
- **Part 3** is the gap list as independent stories (`US-nn`). Each says what is missing, the evidence, how to tell it is done,
  what it depends on, which files it touches, and a size. P0 = the app is not usable or shippable without it. P1 = core navigation
  quality. P2 = polish and reach.
- **Part 4** is the collision map: which stories share files, so parallel builders do not step on each other.
- **Part 5** is what only Aditya can unblock, and what this analysis could not verify.

Existing open issues are cited as `#nnn` where a story overlaps one, so nobody builds it twice.

---

## Part 1. What makes a navigation app really good

Ranked by what makes a driver stop trusting or stop using the app. Lowbridge's own hero feature (lane guidance) is deliberately
not first: drivers forgive a missing lane picture long before they forgive a wrong turn or a dead screen.

1. **It never abandons you.** Guidance keeps running with the screen locked, in another app, through a tunnel, with a weak GPS
   signal, with no data connection. A route in progress is never lost to an app restart or a phone call.
2. **The route is right and the ETA is honest.** Routes match what a local would drive. ETA is within about 10% on real drives,
   including rush hour. Wrong-way starts, U-turns, and "turn left onto a road that is closed" are rare and recoverable.
3. **You can find the place.** Any US address, business, brand or category resolves in a few keystrokes, ranked by where you are,
   forgiving of typos, with the right entrance or pin. Home, Work, recents and favourites are one tap.
4. **Instructions a human would give.** "In a quarter mile, keep right to take exit 4A toward Raleigh", "then turn left", lane
   advice early enough to act, roundabouts that count exits, no repeated or stale prompts, correct road names and shields.
5. **The map matches reality and is calm to read.** Roads, one-ways, shields, exits, POIs, parks, water, airports, hospitals,
   buildings; labels that never overlap or flicker; smooth at 60 fps; day and night themes; readable at a glance in under 2 s.
6. **Live conditions.** Traffic colours, incident and closure awareness, automatic reroute when another way is faster, work zones,
   speed-limit and camera warnings, weather and hazard alerts.
7. **Trip logistics.** Stops along the way (gas, food, EV charging, parking, rest areas), arrive-by and leave-at, route choices with
   honest trade-offs (tolls, highways, ferries, time), toll awareness, parking near the destination, share ETA.
8. **It lives where the driver lives.** CarPlay that works end to end without touching the phone, Siri and Shortcuts, lock-screen
   and Dynamic Island guidance, widgets, Apple Watch, open-in from other apps, share a place or route.
9. **Offline and low-signal behaviour.** Saved areas and trips work in airplane mode; the app fails clearly, not silently, on a
   poor connection; downloads are polite on cellular and battery.
10. **Trust and operations.** A privacy story people can read, no surprise data use, crash and performance telemetry (on-device or
    opt-in), a release pipeline, accessibility, and data that refreshes monthly without a developer in the loop.

For reference, Apple Maps, Google Maps and Waze all do 1 to 9 well; Waze leads on 6 (crowd-sourced) and Google on 3 and 7.
Lowbridge can credibly win on 4 (lanes), 5 (calm, design-led interface) and the vehicle-restriction filter, and must reach
parity on the rest for a US launch.

---

## Part 2. Truth table: what is wired into the app today

"Wired" means reachable by a normal user in the app on `main`, not just present as code, a test or a launch argument.

| Capability | State | Evidence |
|---|---|---|
| Vector map, Light/Dark, 4 looks, pan/zoom at 60 fps | Wired (US basemap streamed from R2) | `MapStyle.swift`, WW-2, WW-0c |
| World skeleton view-only outside the US | Wired | WW-3, WW-19 |
| Routing anywhere in the US from fetched cells | Wired, network required, trips over 400 km refused | `CellDirections.swift` (`maxTripKm = 400`), `CellSource.swift` |
| Routing from an installed region graph (offline) | Only if a developer copies files in; no default manifest, so a normal install has none | `RegionsView.swift` (manifest URL is a text field), `regions.md` "by default none is configured" |
| Place search | **NC only**, and only if the NC index file was copied in by hand. A fresh install has no search at all | `PlaceSearch` opens one local sqlite (`SearchBar.swift`); `search-1.4-publish.md` "publishing the file changes nothing on any phone" |
| Search along route, stop categories, brands | Wired, NC index only | `app/AlongRoute`, `StopCategories.swift` |
| Alternatives (up to 3 routes) | Region graph only; none on the US cell path | `Routing.swift` compute(): `if !navigating && cellEngine == nil { ... addAlternatives }` |
| Live traffic (TomTom flow tiles) | Region graph only, needs the user's own TomTom key typed into About; no traffic on the map, no traffic reroute (#200 open) | `Routing.swift`, `LiveTrafficSettings.swift`, `traffic.md` "Out of scope: rerouting during the drive" |
| Learned (ML) travel times | Opt-in launch flag, placeholder fitted on Porto taxis | `Routing.swift` `-learned YES`; `speeds.md` "Placeholder" |
| Turn-by-turn card, spoken prompts | Wired, **foreground only** | `ManeuverCard.swift`, `VoiceGuide.swift`; no `UIBackgroundModes` in the project |
| Off-route detect and reroute | Wired (cells path too; needs network for new cells) | `Routing.swift` reroute() |
| Lane strip, lane moments, lane stage, lane estimator | Wired (LB-091). Validated on the simulator and synthetic motion only; real-road accuracy unknown | `results/m8/LB-091.md` |
| Road signs, traffic lights, warnings chip, speed-limit badge | Wired | LB-040, LB-041, LB-099 |
| Free drive (no route) | Wired | LB-046 |
| Vehicle profile and restriction filter, avoid tolls/highways/ferries | Wired | `VehicleProfileView.swift` |
| Home/Work/favourites/recents | Wired, device-local only (no iCloud) | `Places.swift`, PRIVACY.md |
| Voice trip planner | Wired; on-device LLM no-go, deterministic parser 91.4% | LB-065, LB-088 |
| Route simulator | Wired | LB-092 |
| CarPlay | Scaffold: map, trip preview, guidance, lane guidance, voice. Entitlement applies to simulator builds only; no search, favourites or alternatives in the car | `CarPlaySceneDelegate.swift`, `CarPlay.entitlements` |
| 3D landmarks | Three hand-made Durham models behind `-landmarks YES` | `Landmarks.swift` |
| Offline "save area / save trip" | Not built (#299). Only the NC region file counts as a saved area | `TileSource.swift`, WW-2 |
| App icon, asset catalog, signing team, privacy manifest, localization | None exist in the repo | `git ls-files` finds no `.xcassets`, `.xcstrings`, `PrivacyInfo.xcprivacy`; `DEVELOPMENT_TEAM = ""` |
| Route quality evidence | 500 NC trips vs Valhalla/OSRM/TomTom; one evening of 20 live ETA trips; no real drive; nothing outside NC | `results/rq/*` |

What this adds up to: the engine and the data pipeline are far ahead of the shell around them. A person who installs the build
today sees a map and can long-press to route anywhere in the US while online, but cannot search outside a hand-copied NC file,
loses guidance when the screen locks, cannot go further than 400 km, gets one route with no traffic outside NC, and cannot ship it.

---

## Part 3. The gaps, as independent stories

Sizes: S = under a day for one agent, M = 1 to 2 days, L = 3 or more days or needs the Mac for long builds.
"Mac" = needs Aditya's Mac (Geofabrik, Swift toolchain, Xcode, device, R2 credentials).

### Lane A. Platform and shipping (single owner: touches the Xcode project)

**US-01 Background navigation (P0, M).**
Missing: no `UIBackgroundModes` (location, audio), no `allowsBackgroundLocationUpdates`, only When-In-Use permission, MapLibre's
user-location is the only fix source. Guidance, reroutes and voice stop on lock or app switch. Voice uses `.duckOthers` only, with
no interrupt-spoken-audio option, so podcasts and phone navigation prompts fight.
Done when: a 20 minute simulated and a real locked-screen drive keep fixes, reroutes and spoken prompts going; the blue status bar
shows; a phone call or Siri interrupts and then guidance resumes; battery cost per hour is measured and recorded.
Depends on: none. Touches: `Lowbridge.xcodeproj` Info keys, `MapView.swift` (location), `Routing.swift` (`fix`), `VoiceGuide.swift`,
`LowbridgeApp.swift` scene phase. Note: own a dedicated `LocationService` so the fix source stops depending on MapLibre's puck.

**US-02 Ship pipeline and store basics (P0, M, Mac for signing).**
Missing: asset catalog and app icon, launch screen, signing team, privacy manifest (`PrivacyInfo.xcprivacy` with required-reason
APIs), App Store privacy answers, Always/When-In-Use strings, TestFlight upload (fastlane or `xcodebuild -exportArchive`), build
number/versioning, CI archive job.
Done when: `xcodebuild archive` succeeds from a clean clone, validates in Organizer, and a build is on TestFlight with Aditya as tester.
Depends on: Aditya's team ID. Touches: project file, new `Assets.xcassets`, `.github/workflows`, new `fastlane/`.

**US-03 First-run experience and onboarding (P0, M).**
Missing: the location permission appears cold; no explanation of what the app needs; no first-run data path (see US-05); About
still says "an offline map of North Carolina"; no empty/offline/denied-permission states; no way to enable Always permission later.
Done when: first launch on a clean simulator and device walks through location, motion, microphone and speech only when needed,
works with location denied (search and route preview still work), and never shows an NC-only claim.
Depends on: US-01 (permission copy). Touches: new `Onboarding.swift`, `LowbridgeApp.swift`, `AboutView`.

**US-04 CarPlay entitlement and release configuration (P0, S, Aditya).**
Missing: `com.apple.developer.carplay-maps` is applied to simulator builds only (`CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]`); the
real entitlement request (#8) is open. Done when a device build with the entitlement runs the CarPlay scene in a car or in
Xcode's CarPlay simulator on a device. Depends on Apple approval. Touches: `CarPlay.entitlements`, project file.

### Lane B. Data and hosting (Mac pipeline scripts, no app code)

**US-05 First-run data: a default world manifest and region path (P0, M).**
Missing: a fresh install has no search index and no region graph. The region manifest URL is a developer text field with no default,
the NC region files are copied in by script. So search is empty and every route needs the network. The streamed basemap and cells
are the real path, so the app needs a default manifest (`world.json`) listing the US search, cells and basemap versions, with a
check that an old app reads a new manifest safely.
Done when: delete the app, reinstall, open it: map draws, search resolves a US address, a route works, all from the default
manifest, with no hand-copied files; the NC region becomes an optional offline saved area (see US-09).
Depends on: US-06, #300. Touches: `app/Regions`, `TileSource.swift`, `Regions.swift`, `RegionsView.swift`, scripts/ww.

**US-06 US search data build and shards (P0, L, Mac).** Overlaps #298 (WW-13) and #300 (WW-15); this is the data half.
Missing: only NC has a search index (318 MB, 5.2M addresses). Need the same for 50 states + DC: OSM places, Overture Places
(brands, categories), NAD addresses, Census place/ZIP gazetteer, deduped; cut into zoom-9 shards (about 4x NC's 47 files for the US),
a bundled national gazetteer (states, cities, ZIPs, under 5 MB), and per-shard checksums in the manifest.
Done when: shards for all states are on R2 under a versioned prefix; `scripts/searchq` eval run against a US sample reaches r@5
of 85% or more on held-out address and place classes outside NC; total size and the bucket cost estimate are reported.
Depends on: none (WW-12 is go). Touches: `scripts/ww/search_shards.py`, `scripts/searchq/*`, `scripts/build_search_index.py`,
`scripts/lb084/*`. No app files.

**US-07 Production hosting: custom domain, CDN caching, abuse limits (P0, M, Aditya for the domain).**
Missing: the app reads `pub-beb60f9e...r2.dev`, which is rate-limited, has no CDN and no Cache-Control (noted in `world-coverage`).
Need a custom domain on Cloudflare in front of R2 with long Cache-Control on immutable versioned objects, short on the manifest,
a hotlink/usage guard, monitoring of egress and request counts, and a documented rollback (`world.json` is written last).
Done when: `TileSource.baseURL` is a custom domain, cold-start and tile latency re-measured on cellular (WW-0c gate numbers hold),
and a 10x load test does not breach free-tier limits. Touches: `TileSource.swift`, `CellSource.swift`, scripts/ww/publish*.
Needs Aditya: domain name and a Cloudflare account step he has found complex; the builder can script everything after that.

**US-08 Monthly data refresh as one command (P1, M, Mac).** This is #300. Done criteria as in the issue; add the search shards of
US-06 and a "data version" line in the app's About so a tester can see what they have.

### Lane C. Offline and cache behaviour

**US-09 Save area offline / save this trip (P1, M).** This is #299 and it is the product answer to "no signal on a road trip".
Done when airplane mode draws, searches and routes inside a saved area, the size is shown before download, downloads resume,
and saved data is exempt from the 500 MB cache cap. Add: "prepare my route now" prompt when a route is started on Wi-Fi.

**US-10 Prefetch along the route and survive signal loss (P1, M).** This is #294 plus: a visible "roads for the rest of this
trip are on your phone" state, a graceful message when a reroute needs a cell that is not cached and there is no signal
(today `offlineRerouteMessage` just tells the driver to head back to the route), and a test that cuts the network at the halfway
point of a 300 km simulated drive.

### Lane D. Engine: long trips, memory, features on the cell path

**US-11 Long trips and memory (P0, L, Mac).**
Missing: `maxTripKm = 400` means "Trips this long aren't supported yet." for New York to Chicago. Open items in `results/ww/WW-20.md`:
choose highway cells along a corridor (61 MB of hw cells for NY to Los Angeles today), a coarser motorway-and-trunk level for the
long middle of a trip, peak memory (1.2 GB for Durham to Asheville on an iPhone 15 Pro; Dallas to Fort Worth fetches 28.8 MB),
time zones for cross-zone trips, early "no road connection" for Alaska or Hawaii crossings (partly done in #311).
Done when Seattle to Miami routes on an iPhone 15 Pro under 1 GB peak, 20 long trips match a whole-graph reference, and a long
trip's first guidance appears in under 10 s on LTE with cold cache.
Touches: `engine/swift/LowbridgeEngine/Sources/LowbridgeEngine/Cells/*`, `CellDirections.swift`, `scripts/ww/*`.

**US-12 Alternatives, traffic and horizon on the cell path (P0, M).**
Missing: on any trip outside the installed region, `compute()` skips `addAlternatives` and `applyLiveTraffic` because they match the
region graph (`cellEngine == nil` guard), so the US gets one route and no traffic. Also traffic overlays and learned speeds key off
edge indexes, which change from trip to trip on stitched cells (#295 WW-10).
Done when a Durham to Raleigh and a Seattle to Portland trip both show up to 3 alternatives; the TomTom overlay applies on a cell
route; guidance warnings and the horizon behave the same as on the region graph (spot-check 10 routes).
Depends on: #295 (edge keys). Touches: `Routing.swift`, `CellDirections.swift`, engine `Traffic*.swift`, `Alternatives.swift`.

**US-13 Route correctness at US scale (P1, L, Mac).**
Missing: all route-quality evidence is 500 North Carolina trips (LB-192/197). City trips are still about 7% fast against TomTom,
cross-state 8% slow after intersection costs, and truck suburban trips diverge (overlap 38%). Nothing has been checked in the
dense or unusual parts of the US (New York, Chicago, Los Angeles, Boston, DC, tolls in the Northeast, ferries, mountain passes, Alaska).
Done when `scripts/rq` runs a stratified 1,000 trip US set (10 metros, rural, mountain, toll-heavy corridors, 100 truck trips);
the pass bars in `route-quality` hold per stratum or the misses are listed with causes; weird-route detectors (LB-193) run in CI on
the US set; three real drives (Aditya's, optional) are scored.
Touches: `scripts/rq/*`, `tests/rq`, `results/rq`, engine cost constants.

**US-14 Time-of-day speeds without a TomTom key (P1, L, Mac).**
Missing: ETA at rush hour is wrong for anyone without live traffic, and live traffic requires the user's own TomTom key. The ML
travel-time model is a Porto taxi placeholder and still opt-in. Needs a source of US typical speeds by hour and weekday. Candidate
sources (not verified in this analysis, check licences first): FHWA HPMS functional-class speeds, state DOT open speed data,
open probe datasets, or our own on-device history. Decide the data path before building.
Done when `cost_model: learned` is the default for US routes, has a US-trained file keyed by edge key (#295), and ETA error on the
LB-199 live set is no worse than typical-speed TomTom within 10% on at least 80% of trips at three times of day.
Depends on: #295, a data decision (see Part 5). Touches: `ml/traveltime/*`, `docs/interfaces/speeds.md`, engine `CostModel.swift`.

**US-15 Speed limit and attribute coverage (P1, M, Mac).**
Missing: OSM `maxspeed` exists on 58% (NC) of major-road length, 83.5% in the Triangle. Where it is missing the badge is blank and
cost falls back to class defaults. Fill gaps with state defaults by road class and area (OSM "default speed limits" rules), flag
inferred limits differently in the UI, and sample-check 200 roads across 10 states. Also measure `turn:lanes` and signal/stop-sign
coverage by state (LB-038 was NC, Baden-Wuerttemberg and one Indian zone only).
Done when the badge is never blank on a road the route uses (inferred limits shown in a lighter style) and a coverage report by
state is in `results/`. Touches: `engine/build/*`, graph format notes, `SpeedLimitBadge.swift`.

**US-16 Tolls and costs (P2, M).**
Missing: the graph knows `toll=yes` only as a flag. No toll amounts, no E-ZPass or SunPass awareness, no "this route has tolls" line in
the route cards, no per-route cost (tolls plus fuel). Start with "toll road" and an estimate range per state from open data; do not
claim exact prices. Done when each route card says whether it has tolls and where, and the avoid-tolls choice is on the route
screen, not buried in vehicle settings. Touches: `RoutePanel.swift`, route choices UI, engine route response.

### Lane E. Search client and place pages

**US-17 Search in the app from shards (P0, L).** This is #298. Add to its criteria: typing "nearest gas", "ATM near me",
a category chip row (Gas, Food, Coffee, Parking, Hotels, EV charging, Rest areas, Pharmacy) under the search field; recent searches;
"Search this area" when the map has moved; voice entry with the same engine; and the result list showing distance and open-now
where Overture has hours.
Done when: from a Seattle fix, "Space Needle", "1600 Pennsylvania Ave Washington DC" and "coffee in austin" resolve in under
300 ms warm and 1.5 s cold; the 20 LB-079 queries do not regress; works with a cold cache offline for saved areas.
Touches: `app/Search`, `SearchBar.swift` (`PlaceSearch`), `app/AlongRoute`. Depends on US-06.

**US-18 Place card, tap-to-select and a sane long-press (P0, M).**
Missing: tapping the map does nothing except choose an alternative route; no place card (name, address, category, hours, phone,
website, distance, "Directions", "Add stop", "Save", "Share"); long-press sets a start first and a destination second, which is
the opposite of every other map (long-press should drop a pin with Directions). Search results list only a name and a line.
Done when tapping a building, POI label or road shows a card; long-press drops a pin with an address from reverse lookup
(nearest address point or street); "Directions" is the primary button; the start can be set from the card ("Directions from here").
Depends on: US-17 (reverse lookup from shards) and US-19 (POI layer). Touches: `MapView.swift` (taps), new `PlaceCard.swift`,
`Routing.swift` (`longPress`, `setDestination`), `SearchBar.swift`.

**US-19 Reverse geocoding and "where am I" (P1, S).** Needed by US-18 and by the arrival screen: nearest address or intersection
from the shards or the graph. Done when a dropped pin and the current location show "123 Main St, Durham NC" offline for saved
areas. Touches: `app/Search`.

### Lane F. Map content and style

**US-20 POIs and landmarks on the map (P1, M).**
Missing: the style has water, parks, buildings, roads, rail, shields, and place names only. No POI layer at all: no gas, food,
parking, hospitals, airports, schools, malls, rest areas, EV chargers; no airport, hospital or campus areas; no one-way arrows; no
house numbers at high zoom; no bridge and tunnel casing treatment; no transit. Protomaps tiles carry `pois`; the sprite and
filters are not used.
Done when POI icons by category show from z14 with collision handling, category tint matches the Theme tokens, airports,
hospitals, universities and shopping areas are drawn, one-way arrows and house numbers show at z17, and fps on the iPhone 15 Pro
stays at the WW-0c gate (no stall over 250 ms on pinch from z16 to z8).
Touches: `MapStyle.swift`, `Looks.swift`, `MapAssets/sprites`, `MapAssets/glyphs`. Heavy overlap with US-22: same owner.

**US-21 Traffic on the map, incidents and closures (P1, M).** Depends on a data decision for the source (see Part 5).
Missing: no coloured traffic layer, no incident icons, no work zones, no closure rendering; #200 only reroutes. Data candidates
(verify licences before use): TomTom flow and incidents tiles (needs a key and has caching limits), USDOT work zone data feeds
(WZDx) and state 511 feeds (varying licences), OSM closures. Done when the map can show flow colours and incidents along the active
route and a closure on the route triggers an automatic reroute prompt with the time saved.
Touches: `MapStyle.swift` (traffic source), new `TrafficLayer.swift`, `Routing.swift`, `LiveTraffic.swift`.

**US-22 Label quality and style polish at US scale (P1, M).**
Missing: tile content has only been viewed in NC and Durham; there is no review across US regions (Spanish names, long names,
Hawaii and Alaska, Native lands, tiny towns vs big cities); label density and collision at z8 to z13 for the world skeleton to the
US handoff; highway shield coverage beyond Interstates (the style special-cases `US:I`; US and state routes use `generic_shield`).
Done when a 30-location screenshot review (day and night) is written up and its defects fixed; US route shields and state route
shields have their own sprites. Touches: `MapStyle.swift`, `Looks.swift`, `scripts` sprite tools.

**US-23 3D buildings and landmarks at scale (P2, L, Mac).** Approved intent: landmarks on by default. Reality: three Durham GLB
files behind `-landmarks YES`, and an extrusion look. Need either Overture building heights for extrusions at z15+ with a memory
budget, and a short list of national landmarks (hand-picked or generated) so a driver sees the Space Needle or the Gateway Arch
in Overview and Cruise. Done when extrusions are on by default in Depth look in the 20 largest metros without the memory regression
measured in LB-090 and a landmark list of at least 30 covers well-known places. Touches: `Landmarks.swift`, `LandmarkBench.swift`,
`scripts/lb074`.

### Lane G. Guidance runtime and instructions

**US-24 Positioning that survives bad GPS (P0, M).**
Missing: no tunnel or urban-canyon handling (grep for dead reckoning finds nothing outside the arrival estimator); the car stays
frozen or jumps when fixes stop; no accuracy gating beyond the matcher's hysteresis; no use of CoreMotion for speed continuity.
Done when a 60 s GPS dropout inside a route continues along the route at the last speed with an "approximate position" state,
re-snaps on recovery without a false reroute, and the replay harness covers a tunnel, an elevated highway over a frontage road and
a parking-structure exit. Touches: `app/Guidance` (`RouteTracker`, `MatchedTracker`), engine `MapMatcher.swift`, `Routing.swift`.

**US-25 Instruction wording and chaining (P1, M).**
Missing: only the next maneuver is spoken, with fixed threshold sets (`VoicePrompts.swift`); there is no "then" chaining for close
maneuvers ("turn right on Main, then immediately turn left"), no lane advice in speech ("use the right two lanes"), no
"continue for 42 miles" reassurance on long highway legs, no exit-number readback beyond the instruction text, no
"keep right at the fork" disambiguation, no spoken traffic or ETA changes. Roundabouts count exits; complex interchanges and
US-specific cases (jughandles, Michigan lefts, continuous-flow intersections, toll plazas, HOV lanes) are not handled.
Done when a reviewed list of 50 real US maneuver cases yields the spoken text a human reviewer would accept, the unit tests lock
the phrasing, and the lane moments feed speech. Touches: `app/Guidance` `VoicePrompts.swift`, engine `Maneuvers.swift`.

**US-26 Voice quality, volume and settings (P1, S).**
Missing: voice is the best installed `en-US` AVSpeech voice (premium voices are not prompted for), no volume control relative to
media, no guidance volume setting, no "mute during calls", no alerts-only mode, no Siri/music mixing option, no language choice,
imperial distances only.
Done when About > Voice lets the driver pick voice (with a download hint for premium voices), guidance volume, alerts-only and
units (auto, miles, km); settings are saved and tested on device with Bluetooth and CarPlay audio. Touches: `VoiceGuide.swift`,
`RoadWarningVoice.swift`, `AboutView`. Overlaps US-01 on `VoiceGuide.swift`.

**US-27 Arrival and parking (P1, M).**
Missing: arrival is a card that says "You have arrived"; no side-of-street ("destination on the right"), no parking suggestions,
no "walk the last 200 m" handoff, no end-of-trip summary, no "park here" memory.
Done when arrival says which side, offers parking nearby (OSM `amenity=parking` and Overture), keeps the pin visible for a walking
handoff to Apple Maps, and offers to save the parking spot. Touches: `ManeuverCard.swift`, `RoutePanel.swift`, `Routing.swift`.

**US-28 Trip persistence and resume (P0, S).**
Missing: no saved navigation state. A kill, crash, phone call or memory-pressure eviction during a drive ends the route, and the
driver has to search again. Done when the app restores the active route, stops and progress within 10 s of relaunch and offers
"Resume navigation", with a test that kills the app mid-simulated drive. Touches: `Routing.swift`, `RouteModel` persistence file.

**US-29 Reroute and rerouting policy at US scale (P1, M).**
Missing: reroute uses two fixes over 40 m, which at 70 mph on a parallel frontage road or a divided highway with wide medians can
misfire; there is no "better route found" suggestion for traffic (#200), no "avoid this road" or "road closed" action for a
driver who sees a closure, no reroute off a road that is slower than predicted. Done when replays of 10 divided-highway and
frontage-road drives produce no false reroutes, and a "road closed ahead, route around" button works from guidance.
Touches: `Routing.swift`, `OffRouteDetector`, engine `Avoid.swift`.

**US-30 Speed limit, camera and hazard alerts as a product (P1, M).**
Missing: the badge exists. No over-limit chime (only red text), no school-zone time awareness, no red-light and speed camera
data beyond OSM `speed_camera` nodes (and legality by state is a setting), no railroad crossing countdown, no weather or road
condition alerts, no emergency vehicle warnings. Start with an optional chime, tested legality table by state with sources, and
the OSM enforcement tags; keep crowd-sourced alerts out of scope for now.
Done when over-limit chime and speed-camera alerts follow a state legality table with citations, and each alert type has a setting.
Touches: `RoadWarnings.swift`, `RoadWarningVoice.swift`, `SpeedLimitBadge.swift`.

### Lane H. Route planning screens

**US-31 Home and route-choice screen (P1, M).** This is #216 (UI-12). Add: depart-at and arrive-by (engine already takes
`departure_time`; the app never sends it), per-route tags (tolls, highways, fewer turns, vehicle fit), a plain sentence about why
the alternative is slower or faster, and a route preview that fits the whole route and keeps it visible while choosing.

**US-32 Stops along the route screen (P1, M).** This is #217 (UI-13). Depends on US-17 (shards) so it works outside NC.

**US-33 Trip with stops and arrive-by (P1, M).** This is #218 (UI-14). Depends on US-31.

**US-34 EV and fuel awareness (P2, L).** Vehicle profile has no powertrain. EV drivers need charger search and range-aware
routing; gas drivers need "gas before you run out" on long trips (the trip solver has a fuel stop for voice plans, nothing in the
normal flow). Candidates: public US charger data (AFDC), OSM `amenity=charging_station`; verify licence and freshness. Done when a
long trip with a low battery or tank suggests a stop in range. Touches: `VehicleProfile.swift`, engine route request.

### Lane I. CarPlay

**US-35 CarPlay end to end (P0, L, needs US-04).**
Missing in the car without the phone: no search (`CPSearchTemplate`), no Home/Work/favourites/recents list, no category shortcuts,
no alternatives (a single `CPRouteChoice`), no guidance speed limit or lane stage visuals beyond lane metadata, no way to add a
stop, no reroute notifications (`CPNavigationAlert`), no terms for "Resume trip" after the car restarts, and the CarPlay path is
untested on a real car or the CarPlay simulator on a device.
Done when a person can get in the car, connect, say or type "Chick-fil-A", pick a route, drive with guidance and lanes, hear
reroutes, and arrive, without touching the phone; screenshots from the CarPlay simulator are in `results/`.
Overlaps #213 (lane stage on CarPlay). Touches: `app/Lowbridge/Lowbridge/CarPlay/*` only, plus search APIs from US-17.

### Lane J. System integration

**US-36 Lock screen, Dynamic Island and Live Activity guidance (P1, M).** With US-01 in place, show the next maneuver and ETA on the
lock screen and in the Dynamic Island with ActivityKit, plus a stop-navigation control. Done when a locked iPhone shows distance,
instruction and ETA updating every few seconds, and ending navigation ends the activity. Touches: new widget extension target
(project file shared with US-02: coordinate).

**US-37 Siri, Shortcuts, URL schemes and open-in (P2, M).** The app has no URL types, no App Intents, no `MKDirectionsApplicationSupportedModes`,
no share extension. Need: `lowbridge://route?...`, geo: and Apple Maps link handling, an App Intent "Navigate to <place>" and
"Take me home", share a place into the app, and share the ETA with a contact (a static link; no server). Done when "Hey Siri, navigate
home with Lowbridge" works and a shared Apple Maps or Google Maps link opens as a destination.

**US-38 Saved places sync and export (P2, S).** Saved places are device-local only and excluded from backup, so a new phone starts empty.
Offer an opt-in iCloud (CloudKit private database) sync or a user-controlled export file. Touches: `app/Places`, `Places.swift`, `PrivacyView`.

**US-39 Apple Watch and widgets (P2, M).** Next maneuver on the Watch via Live Activity mirroring, a widget for Home/Work ETA. Low value until
US-36 lands.

### Lane K. Quality, accessibility, operations

**US-40 Device and battery qualification (P0, M, Mac and device).**
Missing: no measured battery, thermal or memory for a long drive; `free_drive_device_run.sh` is "the device battery run, not run yet";
lane estimator and map rendering at once have not been profiled for 2 hours; memory 1.2 GB peak on route join. Done when a 2 hour
simulated drive on the iPhone 15 Pro (and an older 12 or 13) records battery percent per hour, thermal state, peak memory, dropped
frames, and stays below the thresholds written into the story (suggested: under 15% per hour with screen on and charger off,
nominal or fair thermal, peak under 1 GB, no jetsam). Touches: scripts and a hidden diagnostics screen only.

**US-41 Accessibility pass (P1, M).** VoiceOver labels and ordering for the maneuver card, lane stage, route cards, search results and
place card; Dynamic Type up to AX3 on non-driving screens; Reduce Motion for the camera swoops; high-contrast token check;
touch targets (56 pt driving buttons already in Theme); captions for spoken-only alerts. Done when an Accessibility Inspector audit
is clean on the 10 core screens and a VoiceOver walk-through of "search, route, start" is recorded. Late pass over `Lowbridge/*.swift`
views, so schedule it after the UI stories.

**US-42 Localization-ready strings and Spanish (P2, M).** No `.xcstrings`, all strings are literals, voice instructions are generated in
English by the engine (`options.language` supports only `en-US`). Move UI strings to a catalog first; add Spanish instructions as the
first non-English language (large US population) once the engine template layer exists. Touches: all views, `Maneuvers.swift`.

**US-43 Crash, performance and field diagnostics without tracking (P1, S).** The privacy stance forbids third-party telemetry. Use
MetricKit and Xcode Organizer crash reports (no SDK), plus an in-app "Send diagnostics" share sheet that exports a redacted log the user
chooses to send. Done when a crash on a TestFlight tester shows in Organizer with symbols and the diagnostics export has no
coordinates by default. Touches: `AppDelegate`, a new `Diagnostics.swift`.

**US-44 Automated UI and replay tests in CI (P1, M).** CI runs Python and Swift package tests; there is no app-level UI test target and no
GPX/simulated-drive regression in CI (a Durham GPX test exists in the Guidance package). Add an XCUITest target for the 10 core flows on
the simulator (search, route, start, simulated drive, mute, reroute, CarPlay scene) and a nightly job on a Mac runner. Touches: project
file (coordinate with US-02), `.github/workflows`.

**US-45 Privacy and legal review for a public release (P0, S).** PRIVACY.md is good for a no-network app; the app now makes network
requests to our R2 host and optionally to TomTom. Update the in-app privacy screen and App Store privacy labels; confirm attribution
(OSM ODbL, Overture CDLA/Foursquare notices, Protomaps, TomTom if used); terms for TomTom data (no storing, no derivative databases,
attribution) vs. the app distributing a key; a safe-driving notice and a "not for emergency use" note. Touches: `PRIVACY.md`, `PrivacyView.swift`,
`DataLicenses.swift`, About.

---

## Part 4. Collision map and a suggested wave order

Files that two stories would both edit are the real parallelism limit. Give each of these to one owner at a time:

| Shared area | Stories | Rule |
|---|---|---|
| `Lowbridge.xcodeproj/project.pbxproj`, entitlements, Info keys | US-01, US-02, US-04, US-36, US-44 | One agent owns the project file; others send a patch list or land after. Generate new targets in one PR. |
| `Routing.swift` (`RouteModel`) | US-01, US-12, US-18, US-24, US-27, US-28, US-29, US-21 | Biggest hot spot (813 lines). Split `RouteModel` along its seams first (a small refactor PR: location service, trip persistence, reroute policy, alternatives) before the wave starts. |
| `MapView.swift`, `MapStyle.swift`, `Looks.swift` | US-18, US-20, US-21, US-22, US-23 | Style stories (US-20, US-22) share one owner; US-18 only touches tap handling in `MapView.swift`. |
| `VoiceGuide.swift`, `VoicePrompts.swift`, `RoadWarningVoice.swift` | US-01, US-25, US-26, US-30 | US-01 lands the audio session first; others rebase. |
| `app/Search`, `SearchBar.swift` | US-17, US-18, US-19, US-32 | US-17 owns the package API; the rest consume it. |
| `CarPlay/*` | US-35, #213 | One owner. |
| `engine/.../Cells/*`, `CellDirections.swift` | US-11, US-12, US-10 | One owner for the cell router; US-12 only changes what is asked of it. |
| `scripts/ww/*`, R2 | US-05, US-06, US-07, US-08 | Mac pipeline lane; no app code. |
| `scripts/rq/*`, `ml/*` | US-13, US-14, US-15 | Mac data lane; engine constants only through small PRs. |

Suggested waves for a "full steam" parallel build (each bullet can be a separate agent in its own worktree):

- **Wave 0 (day 0, one agent, S):** split `RouteModel` along its seams, add `LocationService`. Unlocks US-01, 24, 28, 29.
- **Wave 1 (P0, parallel):**
  US-01 background nav, US-02 ship pipeline, US-06 US search build (Mac), US-07 hosting (needs Aditya's domain),
  US-11 long trips and memory (Mac), US-12 alternatives and traffic on cells, US-17 search client against the NC shards while
  US-06 runs, US-20/22 map content, US-24 positioning, US-28 resume, US-40 device qualification (starts when US-01 lands).
- **Wave 2 (P0/P1):** US-05 first-run data, US-03 onboarding, US-18 place card, US-35 CarPlay end to end (when the entitlement lands),
  US-09 save area, US-10 prefetch, US-13 US route-quality set, US-25 wording, US-26 voice settings, US-31 route choice screen.
- **Wave 3 (P1/P2):** US-14 time-of-day speeds, US-15 speed-limit gaps, US-21 traffic layer, US-27 arrival, US-29 reroute policy,
  US-30 alerts, US-32, US-33, US-36 lock screen, US-41 accessibility, US-43 diagnostics, US-44 UI tests, US-45 legal.
- **Wave 4 (P2):** US-16 tolls, US-23 3D at scale, US-34 EV, US-37 Siri and URLs, US-38 sync, US-39 Watch, US-42 localization.

Budget note from earlier decisions: default models Sonnet/Haiku; the engine, cell router and route-quality stories (US-11, US-12, US-13,
US-14, US-24) are the ones worth Opus.

---

## Part 5. What needs Aditya, and what this analysis could not verify

Needs Aditya:

1. Apple team ID and the CarPlay navigation entitlement (#8). US-02 and US-04 block on them; US-35 cannot run in a car without the entitlement.
2. A domain name for the R2 bucket and one Cloudflare step (US-07).
3. A decision on where US typical-speed data comes from (US-14) and where live traffic comes from for ordinary users (US-21). Today it is the user's
   own TomTom key; a public app cannot ship a shared key without a server, and Aditya has ruled out running one. Options to put to him: keep
   "bring your own key" as an advanced feature and rely on learned typical speeds as the default; or accept a small proxy later.
4. Whether crowd-sourced alerts (police, hazards) are ever in scope. Not recommended before a user base exists.
5. iPhone checks from the owed list (older device for US-40, a real drive or two for US-13).

Not verified here, so treat as open questions:

- Data-source licences named in US-14, US-21, US-30 and US-34 (HPMS, WZDx and state 511 feeds, AFDC chargers, Mapillary) come from general
  knowledge, not a licence review; check each before building on it.
- Whether the real CarPlay entitlement grants `CPSearchTemplate` for the navigation category (Apple's documentation lists search for
  navigation apps; confirm during US-35).
- Real-road accuracy of the lane estimator (all evidence is synthetic or simulated) and any behaviour of background location with
  MapLibre's location manager; US-01 and US-40 will measure both.
- Everything that only shows on a device (thermals, jetsam, audio routing, Bluetooth). This analysis read code and results files; it did
  not run the app.
