# LB-099: road signs and traffic lights on the map

Simulator drive (Durham, `app/scripts/durham-drive.gpx`), iPhone 17e, Light and Dark.
- `light-signal-ahead.png`: traffic signal icon on the route, chip shows the same light (no duplicate pill).
- `light-stop-sign-and-pill.png`: stop sign icon on the route; the chip shows the stop and the pill "Traffic light in 0.3 mi" shows the next light.
- `dark-signal-ahead.png`: Dark map, signal icon with a light halo, shrinking with distance.
- `free-drive-pill.png`, `free-drive-stop-sign.png`: free drive (no route): icons from the horizon's main path, and the pill under the curve chip.

The light route screenshots were taken before the icon scale was raised slightly (0.42 to 0.5 at zoom 15); the Dark one is the final build.
OSM has no signal timing, so the app shows where a light is and how far, never a countdown to green.
