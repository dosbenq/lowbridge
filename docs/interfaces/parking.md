# Parking near a destination

**Status: v1.** Contract between the curb table builder (`scripts/parking/curbs.py`), the logic (`app/Walk`, `StreetParking.swift` and
`CurbTable.swift`) and the app (`app/Lowbridge/Lowbridge/Parking.swift`).

The app answers "where do I leave the car?" with two lists: lots and garages from the search data (`amenity=parking`), and streets
where a car might be left. It never says a space is empty or that parking is allowed. It says where to look, how much the map knows,
and to check the signs.

## Where the streets come from

The walking tiles (`walk.md`) hold every US street with its class, name, bridges, tunnels, stop signs, signals and crossings, and are
already hosted. `StreetParking.find` reads the tiles within 450 m of the destination and keeps:

| Evidence | When | On the map |
|---|---|---|
| marked | OpenStreetMap marks parking on at least one side (`parking:*`), on any class of street | solid |
| likely | nothing marked, residential or living street | dashed |
| maybe | nothing marked, unclassified or tertiary; or an unpaved home street | dotted |

- Never suggested on a guess: service roads, driveways, parking-lot lanes, secondary, primary, trunk, bridges, tunnels.
- Marked as no parking on both sides: not suggested, drawn thin red.
- Kept clear: 9 m round a stop sign or signal, 6 m round a corner or crossing (the common US rule: 30 ft and 20 ft).
- A street with less than 7 m of clear kerb is left out. At most 4 streets, nearest first, where "likely" counts as 60 m further than
  "marked", and "maybe" as 180 m further.

Not known to the app, so left to the signs: hydrants, driveways, painted kerbs, street cleaning, residential permits that are not
tagged, and whether a space is taken.

## The curb table (`curbs.bin`)

Bundled with the app (`app/Walk/Sources/LowbridgeWalk/curbs.bin`, under 300 KB). One byte for each US street way that OpenStreetMap says something
about: about 112,000 of 31.5 million US street ways (0.36%) in the 21 Dec 2026 planet, so most suggestions are "likely" or "maybe".

`"LBPK"`, one version byte (1), an unsigned LEB128 count, then per way, by ascending id: the difference from the id before (LEB128,
the first from 0) and one byte.

| Bits | Meaning |
|---|---|
| 0-1 | left side: 0 nothing said, 1 parking, 2 no parking |
| 2-3 | right side, the same |
| 4 | a fee |
| 5 | a time limit |
| 6 | a permit or limited access in places |
| 7 | not allowed at some times |

Data (c) OpenStreetMap contributors (ODbL), credited on the map and in About with the rest of the OpenStreetMap data. To rebuild, see
the header of `scripts/parking/curbs.py`.

## The lot table (`lots.bin`)

Same file format. The key is the OpenStreetMap element that a search result names (`n12`, `w34`): `id * 4 + 0` for a node, `1` for a
way, `2` for a relation. The byte: bit 0 multi-storey garage, bit 1 underground, bit 2 a fee, bit 3 customers only, bit 4 private,
permit or otherwise restricted. A restricted lot is not offered; the rest are labelled. Built by `scripts/parking/lots.py`.

## Network

Nothing new is hosted. The list asks for the walking tiles round the destination (`walk.md`), as planning a walk there would.
Without them the lots are still listed, and the app says it has no street data.
