# Traffic overlay (live flow speeds per edge)

**Status: v1** (LB-199: engine overlay, on-device matcher, app client; LB-195 smoke test numbers in `results/rq/LB-195.md`, LB-199
measurement in `results/rq/LB-199.md`). Contract between the traffic fetcher/matcher and the route engine. Out of scope here:
historical or predicted speeds (LB-196 and the ML work), incidents, rerouting during the drive.

## Implementation (LB-199)

| Piece | Where |
|---|---|
| Overlay type, costing, staleness, `route.traffic` | `engine/.../LowbridgeEngine/Traffic.swift` (`TrafficOverlay`, `RouteRequest.traffic`) |
| MVT decoder, matcher, corridor tiles | `engine/.../LowbridgeEngine/TrafficMatch.swift` (`Engine.trafficOverlay`, `Engine.corridorTiles`) |
| Tile client: memory cache bounded by max-age, no key no request, failure means typical speeds; arrival-time hook | `app/Guidance/Sources/LowbridgeGuidance/LiveTraffic.swift` (`LiveTraffic`, `TrafficDelay`) |
| App: Keychain key, toggle, URLSession (ephemeral, no URL cache), attribution | `app/Lowbridge/Lowbridge/LiveTrafficSettings.swift`, `Routing.swift`, `RoutePanel.swift` |
| Mac measurement harness (same engine matcher through `lowbridge-traffic serve`) | `scripts/lb199/eta.py` |

Flow in the app: route at typical speeds and show it; if a key is saved and live traffic is on, fetch the zoom-12 tiles within 1 km
of the route's first 40 min (`horizon_s` 2400, at most 40 tiles), match them on the device, ask for the same route again with the
overlay and replace the shown route if the request is still current; alternatives use the overlay too. Reroutes reuse the trip's
overlay with its age updated (no new fetch: a reroute must not wait for the network) **while it is within the tiles' max-age** (NAV-23b, below); past it a
reroute is planned at typical speeds.

The engine reads no clock: the overlay carries its `age_s`, so the same request and overlay always give the same route. Maneuver
durations stay typical; `route.duration_s` includes the traffic and `route.traffic` says how much (`delay_s`) and where (`profile`, by
distance along the route). The app's arrival estimator (LB-053) adds the delay still ahead (`TrafficDelay.hook`), faded with the
data's age by the staleness rule below, so the ETA at the start is typical + delay, counted once.

The `.graph` file never carries live speeds (see "Cost overlays" in `graph.md`). Live flow arrives as a small in-memory
**overlay** that the engine consults when it costs an edge.

## On a route planned from graph cells (NAV-2)

A cell route's edge numbers belong to the join of the cells loaded for that trip, so an overlay is valid only for the engine it was matched on.

- **Same engine, no fetch**: `CellRouter.routeLoaded(req)` answers on the last join (edge ids stay the shown route's). The best route and every alternative
  must lie in loaded local cells, else it returns nil (the route needs cells; an overlay would then be for the wrong graph). `CellDirections.route`
  strips `traffic` from a request that has to join again.
- **Alternatives**: `CellRouter.routeWithAlternatives(req)` joins the last route's local cells with the `mid` cells (roads up to secondary) of the box
  around each leg, routes with `options.alternatives`, and keeps that wider join as the loaded graph. The app adopts its engine (matcher, guidance), carries the
  overlay over with `Engine.translate(_:from:)`, and asks again with traffic.
- **Overlay between two joins**: `Engine.translate` looks each edge up by (OSM way, source node OSM id, target node OSM id); an edge with no counterpart
  is dropped; a repeated key covers all its edges. This is the lookup #295 (WW-10) wants for learned factors; here it moves only the in-memory overlay.
- **Rest of a route**: `Engine.remaining(of:from:request:)` costs what is left of a route the way a new request would (cost model, intersection costs, overlay).
- **Reroute during the drive** (LB-200, `TrafficRerouter` in LowbridgeGuidance): every `refresh_s` (default **50**, NAV-23b; was 180; `-trafficRefresh`) the tiles ahead of the car are
  refreshed, the rest of the route and the best route from the car are costed under the same overlay, and the new route is taken when it saves more than
  `minSaving_s` (120, `-trafficMinSaving`) or when the route ahead uses a closed edge the new one avoids; nothing for `cooldown_s` (300) after a reroute.
  Spoken prompt through `VoiceGuide.readBack`.
- **Fixtures**: `SyntheticFlow` writes real flow tiles from a made-up jam or closure along a route; the app's `-trafficFixture "jam=20:45:35,closure=60:61.5:90"`
  serves them instead of TomTom (no key, no request) so the decoder, matcher, cache, overlay, ETA and reroute run unchanged.

## Source

TomTom Orbis Maps Traffic Flow, vector tiles, API version 2:

```
GET https://api.tomtom.com/maps/orbis/traffic/flow/vector/tile/12/{x}/{y}?apiVersion=2
    &attributes=tags(road_category,road_subcategory,relative_speed,absolute_speed,openlr,part_of_two_way_road,road_closure)
Header: TomTom-Api-Key: <key>      (never in the URL, never logged)
Accept: application/vnd.mapbox-vector-tile, Accept-Encoding: gzip
```

- Web Mercator XYZ tiles, MVT layer `Traffic flow`, extent 4096, `LineString` pieces, **one per direction**, drawn in the
  direction of travel. `relative_speed` 0 to 1 (against free flow), `absolute_speed` km/h rounded to 5, `road_closure` present when closed,
  `openlr` stable between fetches (identical on 153 of 153 pieces 15 min apart).
- Chosen zoom **12** (about 7.9 km tiles, 16 to 70 KB): same road coverage as z14, about 4.5 times fewer requests per city trip and 6 times fewer per highway trip (+1 km corridor).
- Response is cacheable for 60 s (`Cache-Control: max-age=60`); the feed's data version advances about every minute.

## Overlay format

In memory only. One overlay entry per **directed graph edge id** (the `EDGES` index of `graph.md`):

| Field | Type | Meaning |
|---|---|---|
| `edge` | `u32` | edge id |
| `rel_pct` | `u8` | current speed as a percent of free flow, 1 to 100 (`relative_speed` x 100, floored at 5 for a moving road) |
| `abs_kmh` | `u8` | TomTom `absolute_speed`, kept for display and validation only |
| `closed` | bit | `road_closure` set |
| `tile` | `u8` index | which fetched tile it came from, for age |

and per tile: `{z, x, y, fetched_at, data_version}`. Edges not in the overlay use the base `weight_ms` unchanged.

On the wire (`RouteRequest.traffic`, JSON) the overlay is `{"edges": [[edge, rel_pct], ...], "closed": [edge, ...], "age_s": n,
"observed_at": iso8601?, "graph_built_at": string?, "source": "TomTom"}`; `abs_kmh` and the per-tile index stay in the matcher.
`graph_built_at` must equal the loaded graph's `built_at` (else the overlay is ignored with `traffic_ignored`).

**Costing**: `time_ms = weight_ms * 100 / rel_pct` for a covered edge, never less than `weight_ms`, where `weight_ms` is the request's own
edge weight (base, learned or with intersection costs); junction delays at the end of an edge (costs.md) are not scaled. The engine multiplies **our** free-flow
time by TomTom's relative speed; it does not substitute `absolute_speed`, because TomTom's free-flow speeds on local roads sit about 25%
below our OSM-derived speeds (median ratio 0.83, tertiary and street 0.75) and substitution would slow every covered street. `closed` edges get a
10 hour search penalty (not travel time, like the avoid penalties) rather than a ban, so a route can still start or end on them; a route
that still uses one gets a `traffic_closure` warning.

## Matching TomTom pieces to edges

Done on the fly for each fetched tile (about 10 ms per piece in Python, 2,037 pieces in a few seconds; Swift unmeasured):

1. Decode the MVT (pieces are short polylines with tile coordinates 0 to 4095). Drop duplicates across tiles by `(openlr, start point)`; keep the longest.
2. Sample the piece every 8 m (local equirectangular metres). Look up graph edge samples (also every 8 m, in a k-d tree over the tile's bounding box plus a 50 m margin) within **15 m**.
   Keep a candidate only if its bearing is within **35 degrees** of the piece's bearing there (edges are directed, pieces are directed).
3. The piece matches if at least **70%** of its samples have a candidate. Its edges are those with at least 2 sample hits (or all samples when the edge is shorter).
4. An edge hit by several pieces gets the length-weighted harmonic mean of their `relative_speed` (time-weighted).
   An edge covering part of a piece takes the piece's value; no interpolation along the piece.

Measured (LB-195, Durham to Raleigh, 2,037 pieces): 99.75% of pieces matched, 100% for motorway, trunk, primary, secondary, tertiary and
street, 97.2% for primary links, 80% for secondary links; 99.9% of our motorway to secondary edges get a speed, 89.6% of tertiary, about 6%
of residential and 2% of service. Median 4 edges per piece, maximum 43. OpenLR decoding is not needed. Region caveat: this was tested on one
metropolitan area and one Interstate; other regions (rural, mountain) should be re-checked before the pass bar relies on it.

**Matching in Swift** (`Engine.trafficOverlay`): the same rules; edge samples are built per tile only for edges passing within about
100 m of a flow piece. Pieces without `openlr` are kept as they are. Measured on live tiles in `results/rq/LB-199.md`.

**Caching of matches**: only for the lifetime of the tile in memory. Do **not** persist OpenLR-to-edge tables or decoded pieces until the terms
question in `results/rq/LB-195.md` is settled (LB-196).

## Rerouting follows max-age (NAV-23b)

TomTom's terms allow keeping a result only within its Cache-Control max-age (60 s). The matched overlay and the delay worked out from it are results of the tiles, so:

- The overlay (`RouteModel.traffic`) carries `trafficExpires`, the earliest `max-age` end of its tiles (`LiveTraffic.overlay(for:)` returns `expires`). `TrafficExpiry.current`
  sends it only before then (age brought up to date); after it a request, an alternative search or a reroute uses typical speeds.
- The arrival-time delay (`TrafficDelay`, `expiresAt`) is 0 from the same moment. The engine's own 10 / 30 minute staleness rule stays as a limit for any caller; the app no longer reaches it.
- Refresh every **50 s** while there is an active route, until the car has been **still for 10 minutes** (`TrafficRefreshGate`: under 30 m along the route in 10 minutes) or has arrived.
  A car creeping or stopped in a jam is not parked: that is when its traffic data is needed. The map layer treats an active route that is not still for 10 minutes as moving too.
  Parked for 10 minutes: nothing is asked for and the data runs out; it refreshes again at once when the car moves. A cached tile is reused only if it was fetched less than 8 s ago (`LiveTraffic.reuse_s`, e.g. by the map layer, which renews its tiles on its own schedule),
  so an overlay always has at least 52 s of life left when the next refresh comes.
- Every request counts in the one monthly `TrafficQuota` (rerouting stops at 95% of 200,000, the map layer at 85%).
- A refresh that gets no data (no network, a failed tile, the allowance) is a **miss**: typical speeds, nothing decided, and the data in hand runs out at its max-age. After a miss two fresh refreshes
  in a row are needed before a saving (not a closure) can change the route (`confirmAfterMiss`), so a flaky connection does not flip the route back and forth.

## Staleness

- Fresh: age at most 10 min, use `rel_pct` as is.
- Aging: 10 to 30 min, blend linearly towards the typical time of the hour (NAV-3; before, free flow), reaching it at 30 min.
- Dropped: older than 30 min: use the base `weight_ms`, `meta.traffic` is `"stale"` and the route has a `traffic_stale` warning. A fetch
  that failed sends no overlay at all (typical speeds, nothing reported).
- Live flow only describes now. The app fetches tiles only for the first 40 min of the route, so later parts have no overlay. A request whose
  `departure_time` is more than 60 min after the overlay's `observed_at` ignores it (`traffic_ignored`; prediction is a separate layer).

## Request budgeting

Free tier: **200,000 tile requests per month** (TomTom pricing page; confirm in the key's dashboard). One tile is one request.

- Tiles for a route: those within **1 km** of the route polyline at z12. Measured over 10 city and 10 highway trips: city 2.5, highway 18.5 (never the bounding box:
  59 tiles at z12 for the same highway trips).
- Fetch at plan time. During navigation re-fetch every **10 min** only tiles on the route within the next 30 to 50 km; younger tiles are served from memory.
- Budget math: plan-only is 5.7 tiles per trip for an 80/20 city/highway mix, about **35,000 trips per month**; with refreshes about 11.2 tiles, about
  **17,900 trips per month**. Highway-only: 10,800 (plan-only) or 4,300 trips (with refresh).
- Keep a monthly counter in the engine host; at 80% of the quota stop refreshing during navigation, at 95% plan-time only for routes over 30 km, at 100% serve
  base weights and warn. A 429 response is also treated as "quota out" until the next hour.
- Parallel requests: 4 at a time, no retry storm (one retry after 2 s). Use `If-None-Match` with the ETag on refresh; whether a 304 is billed was not tested.
- Sharing tiles between users (a server-side cache) would divide these numbers by the number of users in the same area, but needs a terms check first.

## Traffic on the map (NAV-23, US-21)

The map can draw the slowed roads and closures of the same flow tiles rerouting uses, with the owner's own key. It adds no source: the layer asks
`TrafficFeed.live`, so there is one in-memory cache (bounded by max-age) and one place where "no key, no request" holds.

| Piece | Where |
|---|---|
| Classes, view to tiles, refresh and budget rules, GeoJSON (`TrafficMap`, `TrafficMapStore`) | `app/Guidance/Sources/LowbridgeGuidance/TrafficMap.swift` |
| Map source and layers, the passes (`TrafficMapLayer`, `TrafficMapDriver`) | `app/Lowbridge/Lowbridge/TrafficMapLayer.swift` |
| Toggle and legend | `TrafficMapControls.swift`; colors `Theme+Traffic.swift` |
| Fixture for screenshots: `-trafficFixture "map=1"` | `FixtureTraffic.swift`, `TrafficMapFixture.swift` |

- **What is drawn**: only what is worse than usual (green is reserved for road signs): slow (45% to 70% of free flow), heavy (20% to 45%), stopped (under 20%),
  and `road_closure` (dark, dashed). One line per direction, offset to the right of travel. Incidents have no icons: the flow tiles carry closures, not incident points.
- **Off without a key**: `TrafficFeed.activeKey == nil` hides the toggle, the legend and the layer and sends nothing. Turning the toggle off, removing the key or
  switching "Use live traffic" off empties the layer and the map's lines at once.
- **Caching follows TomTom's terms** (a result may be kept only within its Cache-Control max-age, 60 s): each tile's decoded lines are dropped from memory and
  from the map at that tile's own expiry, never kept longer. A tile is asked for again about 7 s before it expires so the visible map does not go empty while it is
  in use; if the refresh fails, the old lines run out at their expiry and the map hides them (no old traffic shown as current). Nothing is written to disk.
- **Budget** (free tier 200,000 tiles a month; rerouting alone is about 200 to 280 requests per driving hour): the layer starts at map zoom 12; asks for at most
  8 zoom-12 tiles per pass, nearest the view centre and within 12 km of it (a tilted camera sees far); each tile about once a minute (about 65 an hour); asks only
  while the car is moving (GPS speed 0.8 m/s, or the map centre or position moved 8 m in 5 s) or the driver touched the map in the last 2 minutes, so a parked,
  untouched phone sends nothing and its lines run out; never in the background; a failed tile waits 30 s; at most 600 requests of its own in any rolling hour.
  Right after each rerouting refresh the layer redraws the tiles in view from the cache without a request. The month's total of all requests (rerouting and map)
  is counted across launches (`TrafficQuota`, a month label and a number in UserDefaults): the map stops at 85% of 200,000, rerouting at 95%. Measured in
  `results/nav/NAV-23.md`.

## Privacy

A tile request reveals an area of about 8 km by 8 km, not a position or a destination. Send no other identifier; the key is the only credential. Tile coordinates
come from the route the user already asked for, so the request must not be logged with the user id.
