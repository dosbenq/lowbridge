"""LB-074: the landmark mesh helpers, the GLB writer and the shipped models."""

import json
import sys
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lb074"))
from geometry import Mesh, area, clean, read_glb, triangulate, write_glb  # noqa: E402
import make_landmarks  # noqa: E402


def tri_area(poly, t):
    (ax, ay), (bx, by), (cx, cy) = (poly[i] for i in t)
    return 0.5 * ((bx - ax) * (cy - ay) - (by - ay) * (cx - ax))


def test_triangulate_concave_cross_keeps_area_and_winding():
    cross = [(1, 0), (2, 0), (2, 1), (3, 1), (3, 2), (2, 2), (2, 3), (1, 3), (1, 2), (0, 2), (0, 1), (1, 1)]
    tris = triangulate(cross)
    assert len(tris) == len(cross) - 2
    assert all(tri_area(cross, t) > 0 for t in tris)
    assert sum(tri_area(cross, t) for t in tris) == pytest.approx(area(cross))


def test_clean_closes_and_orients_counter_clockwise():
    cw = [(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)]
    out = clean(cw)
    assert len(out) == 4 and area(out) > 0


def test_prism_faces_point_outward():
    m = Mesh()
    m.box(0, 0, 4, 2, 0, 3, (1, 1, 1))
    pos, nrm = np.array(m.pos), np.array(m.nrm)
    centre = pos.mean(axis=0)
    for k in range(0, len(pos), 3):
        face = pos[k:k + 3].mean(axis=0)
        assert np.dot(nrm[k], face - centre) > 0
    assert m.triangles == 4 * 2 + 2  # walls and a flat roof (no floor)


def test_glb_round_trip(tmp_path):
    m = Mesh()
    m.cylinder(0, 0, 2, 0, 5, (0.5, 0.5, 0.5), sides=8, roof="cone", roof_height=2)
    size = write_glb(m, tmp_path / "x.glb", "x")
    assert size % 4 == 0 and size == (tmp_path / "x.glb").stat().st_size
    gltf, binary = read_glb(tmp_path / "x.glb")
    pos = gltf["accessors"][0]
    assert pos["count"] == len(m.pos) and len(binary) == gltf["buffers"][0]["byteLength"]
    assert pos["max"][1] == pytest.approx(7)  # glTF y is up
    pts = np.frombuffer(binary[:pos["count"] * 12], dtype=np.float32).reshape(-1, 3)
    assert np.allclose(pts[:, 2], [-y for _, y, _ in m.pos])  # glTF z is south


def test_shipped_models_are_small_and_credited():
    manifest = json.loads((make_landmarks.ASSETS / "landmarks.json").read_text())
    assert len(manifest) == 3
    for e in manifest:
        path = make_landmarks.ASSETS / e["file"]
        assert path.stat().st_size < 200_000
        assert "OpenStreetMap" in e["attribution"] and e["osm"]
        gltf, _ = read_glb(path)
        assert gltf["accessors"][0]["count"] == 3 * e["triangles"]


def test_build_reproduces_the_shipped_models(tmp_path):
    """Rebuilt models match the committed ones (to 1 mm: float rounding differs between platforms)."""
    make_landmarks.build(tmp_path)
    for f in tmp_path.glob("*.glb"):
        (new, a), (old, b) = read_glb(f), read_glb(make_landmarks.ASSETS / f.name)
        assert new["accessors"][0]["count"] == old["accessors"][0]["count"], f.name
        n = new["accessors"][0]["count"] * 3
        pa, pb = np.frombuffer(a[:n * 4], dtype=np.float32), np.frombuffer(b[:n * 4], dtype=np.float32)
        assert np.allclose(pa, pb, atol=1e-3), f.name
