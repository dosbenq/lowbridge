# app

The iPhone app (CarPlay later). `Lowbridge/` is a SwiftUI app with an offline vector map of North Carolina:
MapLibre Native iOS 7.1.0 (Swift Package Manager) draws a Protomaps PMTiles extract kept in the app's Documents folder.

- `Lowbridge/Lowbridge.xcodeproj`: hand-written project, one target, iOS 17+.
- `Lowbridge/Lowbridge/MapStyle.swift`: small driving style (day and night palettes) for the Protomaps v4 schema; follows the system color scheme.
- `Lowbridge/Lowbridge/MapAssets/`: Noto Sans glyphs (Latin ranges, SIL OFL, `OFL.txt`) and the Protomaps v4 light sprite (MIT, derived from tangrams/icons), both from [protomaps/basemaps-assets](https://github.com/protomaps/basemaps-assets). Nothing is fetched at runtime.
- `scripts/get_nc_tiles.sh`: fetches the `pmtiles` CLI (sha256-pinned), extracts NC (zoom 0-14 by default, 372 MB; `MAXZOOM=15` gives 798 MB) from the newest Protomaps daily build into `data/lb013/nc-z<MAXZOOM>.pmtiles`; with `--sim` it builds, installs into the simulator and copies the file into Documents.

Routing (LB-022, `results/m2/LB-022.md`): the app links `engine/swift/LowbridgeEngine` and `app/Search` as local packages and reads `north-carolina.graph` and `north-carolina.search.sqlite` from Documents.
`scripts/sim_data.sh [--build] [launch args]` copies both (and the tiles if missing) into a simulator (env `SIM`, name or UDID; `--build` builds Release, installs and allows location). Long-press sets the start, a second long-press the destination; the search field sets the destination from the current location.
Engine and search run on their own background queues; `RouteLayer.swift` holds the route-line layers. More launch arguments: `-route lat,lon,lat,lon`, `-fly <s>`, `-routeloop <s>`.

Run in the simulator: `app/scripts/get_nc_tiles.sh --sim` (env `SIM="iPhone 18 Pro"`). Launch arguments: `-fps` shows the frame meter, `-camera lat,lon,zoom` sets the start view.
On a phone: see `results/m2/LB-013.md`. Map data © OpenStreetMap contributors (ODbL) and Protomaps basemap credit: shown in small text at the bottom-right of the map (links to openstreetmap.org/copyright), in the About sheet (info button, top-right), and in MapLibre's own attribution sheet (the info button beside the text).
