# NAV-21: place card, tap-to-select, long-press pin, reverse lookup (US-18, US-19)

**Tapping a place or road, or long-pressing, now opens a place card with an address, and Directions is the main button.** A long-press used to set a start first and a destination second; it now drops a pin. Checked on an iPhone 17 simulator with the real hosted map tiles and the published US search shards. The simulator's location was set to Durham, so "from your location" distances are from there.

## What it does

| Gesture | Result |
|---|---|
| Tap a POI label, place label, building, road | card for what the style drew under the finger (`MapTap.swift`, read from the style's own layers by source layer) |
| Tap where the map drew nothing | the named place of the search layers within 40 m, else the road of the route graph within 25 m (unnamed roads too), else the card closes |
| Long-press | a pin and a card with the address under it. While adding a stop with a destination chosen it still adds the stop directly |
| Card | name, category, address, distance, **Directions** (main), **From here** (sets the start; re-routes when a destination exists), Add stop (only with a destination), Save (favourite), Share (Apple Maps link, only on the driver's tap) |

Address (US-19), `PlaceFinder.describe(at:)` in `app/Search/.../ReverseLookup.swift`: the nearest door within 150 m (address points and OSM address rows, from the installed region or the shards around the point), then the town and state from the bundled place list. Without a door the graph's nearest named road is used ("Blackwell Street, Durham NC"), then "Near Durham NC". The lookups give up after 4 and 6 seconds, so the card never waits on a missing connection. When the search layer is not published, `LayerAvailability` supplies the message under the card.

## Evidence

Screenshots, `results/nav/img/`:

| File | Shows |
|---|---|
| `NAV-21-durham-poi.jpg` | tap on the Durham Bulls Athletic Park label: card "Durham Bulls Athletic Park", Baseball, "Near Durham NC" (no door within 60 m of the stadium), 0.3 mi |
| `NAV-21-durham-road.jpg` | tap on Blackwell Street: "Blackwell Street", Tertiary, "Blackwell Street, Durham NC" |
| `NAV-21-durham-pin.jpg` | long-press near Blackwell Street: Dropped pin, "Blackwell Street, Durham NC" (street from the graph: no door within 150 m there) |
| `NAV-21-seattle-pin.jpg` | long-press in downtown Seattle: Dropped pin, **"512 Pine Street, Seattle WA"**, a door from the US shards, 2,346 mi from the simulated Durham location |

The taps and long-presses in these screenshots were run by the debug launch arguments `-tapAt fx,fy`, `-pressAt fx,fy` and `-gestureDelay s`, which call the same code as the finger (`tapTarget`, `onLongPress`) once after the map loads. No finger touched them; the finger path is the UI tests'.

Tests:

| Test | Result |
|---|---|
| `PlaceCardTests` (4 UI tests, offline Durham fixture): tap place then Directions routes; tap road; long-press pin with a "Durham NC" address then From here sets the start; Save becomes Saved | 4 of 4 pass |
| Search package: `describe` and `place(at:)` (Seattle, "510 Pine Street, Seattle WA"), category labels | pass |
| Search package, all 77 | 76 pass; `testDurhamQueriesOnRealIndex` failed once at 59 ms against a 50 ms budget while the Mac was loaded (load average about 9) and passed or failed with load in other runs: a timing test, not touched by this change (not re-run alone) |

## Not verified

- **Hours, phone, website:** neither the search layers nor the tiles carry them, so the card fields exist and show only when a source fills them; none does today.
- A real finger on a device, the card on an iPhone, and VoiceOver reading of the card (identifiers and labels are set, never listened to).
- Taps on buildings: `tapTarget` reads the `buildings` layer; no screenshot of a building tap (the Durham tap at the stadium found the search-layer POI).
- Share sheet contents, the Add stop button's flow (hidden without a destination; tested only for being absent), and Save across relaunch.
- Street fallback uses the region graph or cells that are loaded; in an area with neither, only the door or "Near <town>" shows.
- State on the card is the nearest town's, so very near a state line it can be the neighbour's.
- Full UI test suite and the app tests outside `PlaceCardTests` were not re-run after the rebase.
