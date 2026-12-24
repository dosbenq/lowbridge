# Walking tiles (`.walk`): routing on foot

**Status: v1.** Contract between the builder (`scripts/walk/walk_tiles.py`) and the reader (`app/Walk`, `LowbridgeWalk`).

The road graph and the graph cells hold roads for cars only: no footpaths, sidewalks, crossings or steps. Walking has its own,
smaller format. A walk is short, so the phone reads the few tiles around it and routes on them directly; there is no highway level
and no preprocessing.

## Files

- One tile per zoom-12 Web Mercator tile that has a walkable way (about 8 km across at Durham's latitude).
- A tile is stored as `.walk.xz` (xz, CRC32). Published, the whole set is one PMTiles file, `walk/<version>/walk.pmtiles`
  (tile compression "none": the bytes are already xz). The reader takes a folder of decoded `<x>/<y>.walk` files too.
- A published version never changes. The app names the version it reads (`AppWalkTiles.defaultVersion`).

## Tile bytes (decoded)

`"LBWK"`, one version byte (1), then unsigned LEB128 varints. "Deltas" are zigzag differences from the value before, starting at 0.

| Part | Content |
|---|---|
| strings | count, each string's byte length, then the UTF-8 bytes. String 0 is empty. |
| nodes | count `n`; `n` deltas of OSM node ids; `n` deltas of latitude, then of longitude (degrees x 1e6); `n` bytes of node bits |
| ways | count `m`; `m` deltas of OSM way ids; `m` kind bytes; `m` way bits; `m` name string numbers; `m` node counts; then every way's node indices (into this tile's nodes), as deltas over the whole list |

A segment of a way belongs to the tile of its first node; a piece keeps the far node of its last segment, so the reader joins tiles on
OSM node ids. A way's direction is kept, but a walker may go either way.

**Kinds:** 0 footway, 1 sidewalk, 2 crossing, 3 path, 4 steps, 5 pedestrian, 6 cycleway, 7 track, 8 living street, 9 residential,
10 service, 11 unclassified, 12 tertiary, 13 secondary, 14 primary, 15 trunk.

**Way bits:** bits 0-1 what the map says about a street's sidewalk (0 nothing, 1 has one, 2 none, 3 drawn as its own way); 4 unpaved,
8 lit, 16 unlit, 32 bridge, 64 tunnel, 128 marked crossing, 256 crossing with signals, 512 driveway or parking lane.

**Node bits:** 1 crossing, 2 traffic signals, 4 marked crossing, 8 unmarked crossing, 16 stop sign, 32 blocked to people on foot.

## What is kept

Streets from living street to trunk, and footways, paths, steps, pedestrian streets, cycleways, tracks and bridleways. Left out:
motorways, ferries, indoor corridors, anything tagged `foot=no|private|use_sidepath`, and `access=no|private` without a `foot` tag that
allows it. An unnamed sidewalk takes the name of the parallel street within 25 m; a crossing is named for the street at its nodes, or not at all.

## What the walker is told

The route never says a road or a crossing is safe. Where the map lacks something, the walker is told what to look for:

- A street with no sidewalk on the map (every street tagged as having none, and tertiary and bigger with nothing said).
- A crossing with no crosswalk or signal on the map.
- Stairs, unlit stretches, and a gap between where the person is and the nearest mapped way.

Smaller streets with nothing said about sidewalks (most of the US) are summed up in one line.

## Limits (v1)

- Walks up to 15 km in a straight line.
- Areas (a square mapped as a polygon) are walked along their outline.
- No opening hours on gates and parks, no elevation, no live closures.
