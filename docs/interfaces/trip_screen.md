# Trip screen (PL-8)

The screen that shows a saved trip ([trip.md](trip.md)): the route on the map in one colour per day, the stops grouped by day, and a cost bar.
Logic: `app/TripScreen` (`LowbridgeTripScreen`, Foundation only, `swift test` there; depends on TripModel, TripDays, TripCost, StayPrices). Drawing: `app/Lowbridge/Lowbridge/TripScreen.swift`.

## `TripScreenModel(trip:options:)`

- **Days.** The trip's stored days are authoritative: a saved trip is shown as saved and never re-split. `DaySplitOptions` (PL-5, [day_split.md](day_split.md)) only supplies the drive-time limit
  (default 6 h, per-day overrides); a day whose summed leg duration is longer than its limit has `overLimit = true`.
- **`DaySection`**: number (1-based), title, date, colour, joined `[lat, lon]` polyline, stops, drive time and distance, limit, `overLimit`.
  An overnight stop is the end of one leg and the start of the next; it is listed once per day.
- **Colours** (`DayPalette`): six colours with Light and Dark hex values, reused in order after the sixth day. They avoid red and the app's blue and amber meanings (not checked against colour-blindness simulations). The Light values keep a white day-number badge at 4.5:1 (tested); the badge uses them in both appearances.
  Colour is never the only cue: the legend and list also carry the day number, and an over-limit day has a warning icon and the text "Over the N h daily limit".
- **Cost** (`CostBar`, from `TripCost`, [trip_cost.md](trip_cost.md)): fuel and stays as segments of the typical total, a low to high range, the per-person split by `share_weight`, and the assumptions list.
  - Nights: after each day that is not the last, the end stop's `stay_nights` (1 when unset); after the last day only when `stay_nights` is set.
  - Stay type: mid-range hotel unless `TripScreenOptions.stayType` says otherwise. Season: peak for a start date in June to August, else off-season (also when there is no start date, which the assumptions say).
  - Vehicle: the group's vehicle when saved, else the assumed default (25 mpg). Fuel price: `fuelPricePerGallonUS` or the assumed $3.50.
  - No travellers saved: shown for one person ("You").
  - Always labelled an estimate, fuel and stays only.
- **Formatting** (`TripFormat`) is hand-rolled so the strings are identical on Linux.

## In the app

The trip button (under the pen button) opens the newest trip in `Documents/trips` full screen. `-tripDemo YES` saves a sample North Carolina trip (three days, the second over the limit) and opens it, for screenshots.
