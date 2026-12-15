"""LB-074: small low-poly mesh helpers and a GLB (glTF 2.0 binary) writer. Standard library and numpy only.

Coordinates are local metres: x east, y north, z up. `write_glb` converts to glTF axes (x east, y up, z south).
"""

from __future__ import annotations

import json
import math
import struct

import numpy as np

R = 6_378_137.0


def to_local(lon: float, lat: float, lon0: float, lat0: float) -> tuple[float, float]:
    """Equirectangular metres east and north of (lon0, lat0); exact enough over a few hundred metres."""
    x = math.radians(lon - lon0) * R * math.cos(math.radians(lat0))
    y = math.radians(lat - lat0) * R
    return x, y


def area(poly: list[tuple[float, float]]) -> float:
    """Signed area, positive for counter-clockwise."""
    return 0.5 * sum(x0 * y1 - x1 * y0 for (x0, y0), (x1, y1) in zip(poly, poly[1:] + poly[:1]))


def clean(poly: list[tuple[float, float]]) -> list[tuple[float, float]]:
    """Drops the closing duplicate and repeated points, returns counter-clockwise."""
    out: list[tuple[float, float]] = []
    for p in poly:
        if not out or math.dist(out[-1], p) > 0.05:
            out.append(p)
    if len(out) > 1 and math.dist(out[0], out[-1]) <= 0.05:
        out.pop()
    return out if area(out) >= 0 else out[::-1]


def _inside(p, a, b, c) -> bool:
    def cross(o, u, v):
        return (u[0] - o[0]) * (v[1] - o[1]) - (u[1] - o[1]) * (v[0] - o[0])

    return cross(a, b, p) >= 0 and cross(b, c, p) >= 0 and cross(c, a, p) >= 0


def triangulate(poly: list[tuple[float, float]]) -> list[tuple[int, int, int]]:
    """Ear clipping for a simple counter-clockwise polygon (no holes). Returns index triples, counter-clockwise."""
    idx = list(range(len(poly)))
    tris: list[tuple[int, int, int]] = []
    guard = 0
    while len(idx) > 3 and guard < 10_000:
        guard += 1
        n = len(idx)
        for k in range(n):
            i, j, m = idx[(k - 1) % n], idx[k], idx[(k + 1) % n]
            a, b, c = poly[i], poly[j], poly[m]
            if (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]) <= 1e-9:
                continue  # reflex or flat corner
            if any(_inside(poly[q], a, b, c) for q in idx if q not in (i, j, m)):
                continue
            tris.append((i, j, m))
            idx.pop(k)
            break
        else:  # degenerate leftovers: fan them
            break
    for k in range(1, len(idx) - 1):
        tris.append((idx[0], idx[k], idx[k + 1]))
    return tris


class Mesh:
    """Flat-shaded triangles with one colour per face."""

    def __init__(self) -> None:
        self.pos: list[tuple[float, float, float]] = []
        self.nrm: list[tuple[float, float, float]] = []
        self.col: list[tuple[float, float, float]] = []

    @property
    def triangles(self) -> int:
        return len(self.pos) // 3

    def tri(self, a, b, c, color) -> None:
        a, b, c = (np.asarray(v, dtype=float) for v in (a, b, c))
        n = np.cross(b - a, c - a)
        ln = np.linalg.norm(n)
        if ln < 1e-9:
            return
        n = tuple(n / ln)
        for v in (a, b, c):
            self.pos.append(tuple(v))
            self.nrm.append(n)
            self.col.append(color)

    def quad(self, a, b, c, d, color) -> None:
        self.tri(a, b, c, color)
        self.tri(a, c, d, color)

    def prism(self, poly, base: float, top: float, color, roof_color=None, roof: str = "flat", roof_height: float = 0.0) -> None:
        """Walls from `base` to `top` around a footprint, plus a roof: flat, pyramidal (apex over the centroid),
        or gabled (4-corner footprints only; ridge along the long side)."""
        poly = clean(poly)
        if len(poly) < 3 or top <= base:
            return
        roof_color = roof_color or color
        for (x0, y0), (x1, y1) in zip(poly, poly[1:] + poly[:1]):
            self.quad((x0, y0, base), (x1, y1, base), (x1, y1, top), (x0, y0, top), color)
        if roof in ("pyramidal", "spire", "cone") and roof_height > 0:
            cx = sum(p[0] for p in poly) / len(poly)
            cy = sum(p[1] for p in poly) / len(poly)
            for (x0, y0), (x1, y1) in zip(poly, poly[1:] + poly[:1]):
                self.tri((x0, y0, top), (x1, y1, top), (cx, cy, top + roof_height), roof_color)
            return
        if roof == "gabled" and roof_height > 0 and len(poly) == 4:
            p = [np.array(v) for v in poly]
            long_first = np.linalg.norm(p[1] - p[0]) >= np.linalg.norm(p[2] - p[1])
            if not long_first:
                p = p[1:] + p[:1]
            m1, m2 = (p[3] + p[0]) / 2, (p[1] + p[2]) / 2  # ridge ends over the short sides
            h = top + roof_height
            self.quad((*p[0], top), (*p[1], top), (*m2, h), (*m1, h), roof_color)
            self.quad((*p[2], top), (*p[3], top), (*m1, h), (*m2, h), roof_color)
            self.tri((*p[1], top), (*p[2], top), (*m2, h), color)
            self.tri((*p[3], top), (*p[0], top), (*m1, h), color)
            return
        for i, j, k in triangulate(poly):
            self.tri((*poly[i], top), (*poly[j], top), (*poly[k], top), roof_color)

    def box(self, cx, cy, w, d, base, top, color, roof_color=None, roof="flat", roof_height=0.0, angle=0.0) -> None:
        """Axis-aligned box of width w (east) and depth d (north), rotated `angle` degrees counter-clockwise."""
        c, s = math.cos(math.radians(angle)), math.sin(math.radians(angle))
        corners = [(-w / 2, -d / 2), (w / 2, -d / 2), (w / 2, d / 2), (-w / 2, d / 2)]
        poly = [(cx + x * c - y * s, cy + x * s + y * c) for x, y in corners]
        self.prism(poly, base, top, color, roof_color, roof, roof_height)

    def cylinder(self, cx, cy, r, base, top, color, sides=12, roof_color=None, roof="flat", roof_height=0.0, r_top=None) -> None:
        """Cylinder (or a frustum when r_top is given) with a flat or conical cap."""
        r_top = r if r_top is None else r_top
        ring = [(math.cos(2 * math.pi * k / sides), math.sin(2 * math.pi * k / sides)) for k in range(sides)]
        for (a0, b0), (a1, b1) in zip(ring, ring[1:] + ring[:1]):
            self.quad((cx + r * a0, cy + r * b0, base), (cx + r * a1, cy + r * b1, base),
                      (cx + r_top * a1, cy + r_top * b1, top), (cx + r_top * a0, cy + r_top * b0, top), color)
        cap = roof_color or color
        for (a0, b0), (a1, b1) in zip(ring, ring[1:] + ring[:1]):
            apex = (cx, cy, top + (roof_height if roof == "cone" else 0))
            self.tri((cx + r_top * a0, cy + r_top * b0, top), (cx + r_top * a1, cy + r_top * b1, top), apex, cap)


def write_glb(mesh: Mesh, path, name: str = "landmark", extras: dict | None = None) -> int:
    """Writes one mesh as GLB (POSITION, NORMAL, COLOR_0, uint32 indices). Returns the file size in bytes."""
    pos = np.array([(x, z, -y) for x, y, z in mesh.pos], dtype=np.float32)  # glTF: y up, -z north
    nrm = np.array([(x, z, -y) for x, y, z in mesh.nrm], dtype=np.float32)
    col = np.array(mesh.col, dtype=np.float32)
    idx = np.arange(len(pos), dtype=np.uint32)
    blobs = [pos.tobytes(), nrm.tobytes(), col.tobytes(), idx.tobytes()]
    views, offset = [], 0
    for b, target in zip(blobs, (34962, 34962, 34962, 34963)):
        views.append({"buffer": 0, "byteOffset": offset, "byteLength": len(b), "target": target})
        offset += len(b)  # every blob is a multiple of 4 bytes
    gltf = {
        "asset": {"version": "2.0", "generator": "lowbridge scripts/lb074/make_landmarks.py"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": name}],
        "meshes": [{"name": name, "primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1, "COLOR_0": 2}, "indices": 3}]}],
        "accessors": [
            {"bufferView": 0, "componentType": 5126, "count": len(pos), "type": "VEC3",
             "min": pos.min(axis=0).tolist(), "max": pos.max(axis=0).tolist()},
            {"bufferView": 1, "componentType": 5126, "count": len(nrm), "type": "VEC3"},
            {"bufferView": 2, "componentType": 5126, "count": len(col), "type": "VEC3"},
            {"bufferView": 3, "componentType": 5125, "count": len(idx), "type": "SCALAR"},
        ],
        "bufferViews": views,
        "buffers": [{"byteLength": offset}],
    }
    if extras:
        gltf["asset"]["extras"] = extras
    js = json.dumps(gltf, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    binary = b"".join(blobs)
    total = 12 + 8 + len(js) + 8 + len(binary)
    data = struct.pack("<III", 0x46546C67, 2, total) + struct.pack("<II", len(js), 0x4E4F534A) + js
    data += struct.pack("<II", len(binary), 0x004E4942) + binary
    with open(path, "wb") as f:
        f.write(data)
    return total


def read_glb(path) -> tuple[dict, bytes]:
    """Parses a GLB written by `write_glb` (for tests and size checks)."""
    data = open(path, "rb").read()
    magic, version, total = struct.unpack_from("<III", data, 0)
    assert magic == 0x46546C67 and version == 2 and total == len(data)
    jl, jt = struct.unpack_from("<II", data, 12)
    assert jt == 0x4E4F534A
    gltf = json.loads(data[20:20 + jl])
    bl, bt = struct.unpack_from("<II", data, 20 + jl)
    assert bt == 0x004E4942
    return gltf, data[28 + jl:28 + jl + bl]
