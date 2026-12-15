"""Nearest named settlement within ~15 km (LB-128), used by build_search_index.py.
Distances use the row's own latitude for the longitude scale (cos(lat)), so they are right at any latitude (#146).
"""
import math

CELL = 0.05   # deg; settlement grid cell size (~5.5 km in latitude)


def scell(lat, lon):
    return (round(lat / CELL), round(lon / CELL))


def dist2(lat, lon, la, lo):
    """Squared distance in 'latitude degrees' between (lat, lon) and (la, lo); longitude scaled by cos of the row's latitude."""
    return (la - lat) ** 2 + ((lo - lon) * math.cos(math.radians(lat))) ** 2


def nearest_place(settle, lat, lon, rings=3):
    """Name of the closest settlement in settle (cell -> [(name, lat, lon)]) within rings * 0.05 deg (~15 km), or ''."""
    cy, cx = scell(lat, lon)
    rx = math.ceil(rings / max(math.cos(math.radians(lat)), 0.05))   # a longitude cell is narrower away from the equator
    best, bd = "", float("inf")
    for dy in range(-rings, rings + 1):
        for dx in range(-rx, rx + 1):
            for nm, la, lo in settle.get((cy + dy, cx + dx), ()):
                d = dist2(lat, lon, la, lo)
                if d < bd: best, bd = nm, d
    return best if bd <= (rings * CELL) ** 2 else ""
