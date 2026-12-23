# NAV-21: place card, tap-to-select, long-press pin, reverse lookup (US-18, US-19) — WORK IN PROGRESS

Paused mid-task; this file is a hand-off, not the final write-up.

## Done (committed on story/NAV-21)
- `app/Search`: `ReverseLookup.swift` adds `PlaceFinder.describe(at:)` (nearest door within 150 m, town and state) and `place(at:)` (named POI within 40 m). Search package tests for both pass.
- App: `PlaceCard.swift` (card: name, category, address, distance, Directions primary, From here, Add stop, Save, Share), `MapTap.swift` (what the style drew under a tap: POI, place label, building, road). `MapView` taps go to the card, `Routing.longPress` now drops a pin with the card. A tapped or dropped place draws a pin layer (`place_pin` in Looks.swift). Missing address layer shows the `LayerAvailability` message.
- UI tests `PlaceCardTests` in `app/Lowbridge/UITests`. Last full run: place tap and Save passed; road tap and long-press failed because the graph road under the point had no name. Fixed afterwards (named-road scan, "Near <town>" fallback); not yet re-run.
- Debug launch arguments `-tapAt fx,fy`, `-pressAt fx,fy`, `-gestureDelay s` run the tap and long-press code once after the map loads (for screenshots without a person).

## Next steps
1. Re-run `PlaceCardTests` (`app/scripts/ui_tests.sh -only-testing:LowbridgeUITests/PlaceCardTests`), shared DerivedData folder.
2. Screenshots under `results/nav/img`: POI tap, road tap, long-press pin in Durham and one non-NC place, with network (real tiles and US shards), using the scripted-gesture arguments.
3. Rebase on origin/main, run Search package tests and build the app, finish this doc with measurements and what is not verified.

## Not verified yet / known gaps
- Hours, phone and website: neither the search layers nor the tiles carry them, so the card shows them only when a source fills the fields (none does today).
- Doors come from the address layers; the UI fixture has none, so the offline test covers the street fallback only.
