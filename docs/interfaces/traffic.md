# Traffic overlay (live flow speeds per edge)

**Status: draft** (LB-195 smoke test; numbers in `results/rq/LB-195.md`). Contract between the traffic fetcher/matcher and
the route engine. Out of scope here: engine changes, historical or predicted speeds (LB-196 and the ML work), incidents.

The `.graph` file never carries live speeds (see "Cost overlays" in `graph.md`). Live flow arrives as a small in-memory
**overlay** that the engine consults when it costs an edge.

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

**Costing**: `time_ms = weight_ms * 100 / rel_pct` for a covered edge, never less than `weight_ms`. The engine multiplies **our** free-flow
time by TomTom's relative speed; it does not substitute `absolute_speed`, because TomTom's free-flow speeds on local roads sit about 25%
below our OSM-derived speeds (median ratio 0.83, tertiary and street 0.75) and substitution would slow every covered street. `closed` edges are
treated as blocked for routing but flagged as a "traffic closure" so a route can still start or end on them.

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

**Caching of matches**: only for the lifetime of the tile in memory. Do **not** persist OpenLR-to-edge tables or decoded pieces until the terms
question in `results/rq/LB-195.md` is settled (LB-196).

## Staleness

- Fresh: age at most 10 min, use `rel_pct` as is.
- Aging: 10 to 30 min, blend linearly towards 100% (free flow), reaching it at 30 min.
- Dropped: older than 30 min, or a fetch that failed with no earlier tile: use the base `weight_ms` and report `traffic: stale` in the route's
  warnings (name to be settled with `route.md`).
- Live flow only describes now. For the part of a route that starts more than 60 min in the future, or a trip with a future depart time, ignore the overlay
  (prediction is a separate layer).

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

## Privacy

A tile request reveals an area of about 8 km by 8 km, not a position or a destination. Send no other identifier; the key is the only credential. Tile coordinates
come from the route the user already asked for, so the request must not be logged with the user id.
