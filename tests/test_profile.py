"""Curvature and gradient profiles (graph.md 1.3) on a synthetic road: a 100 m radius right-hand arc and a straight
600 m road running south, over a terrain that rises 5 % towards the north."""
import math
import struct
import zlib

import numpy as np
import pytest

from engine.build import profile
from engine.build.__main__ import main
from tests.graphfile import Graph

LAT0, LON0, RE = 35.9, -78.9, 6371008.8


def ll(east, north):
    return LAT0 + math.degrees(north / RE), LON0 + math.degrees(east / (RE * math.cos(math.radians(LAT0))))


def osm(path):
    nodes, nid = [], iter(range(1, 999))
    def node(e, n):
        i = next(nid); lat, lon = ll(e, n)
        nodes.append(f'<node id="{i}" version="1" lat="{lat:.7f}" lon="{lon:.7f}"/>')
        return i
    s = node(0, 0)
    arc = [s] + [node(100 * (1 - math.cos(math.radians(t))), 100 * math.sin(math.radians(t))) for t in np.arange(3, 91, 3)]
    south = [s] + [node(0, -y) for y in range(20, 601, 20)]
    way = lambda i, refs: f'<way id="{i}" version="1"><tag k="highway" v="residential"/>' + "".join(
        f'<nd ref="{r}"/>' for r in refs) + "</way>"
    path.write_text('<?xml version="1.0"?><osm version="0.6"><bounds minlat="35.8" minlon="-79" maxlat="36" maxlon="-78.8"/>'
                    + "".join(nodes) + way(1, arc) + way(2, south) + "</osm>")


def png(rgb, filt):
    h, w, _ = rgb.shape
    rows, prev = [], np.zeros((w, 3), np.int64)
    for r in range(h):
        cur = rgb[r].astype(np.int64)
        f = filt(r)
        enc = cur if f == 0 else np.concatenate([cur[:1], cur[1:] - cur[:-1]]) if f == 1 else cur - prev
        rows.append(bytes([f]) + (enc & 255).astype(np.uint8).tobytes())
        prev = cur
    chunk = lambda k, b: struct.pack(">I", len(b)) + k + b + struct.pack(">I", zlib.crc32(k + b))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) \
        + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b"")


def terrain(root):
    """z12 tiles around the road; elevation = 100 m + 5 % of the northing."""
    n = 2.0 ** 12
    cx, cy = int((LON0 + 180) / 360 * n), int((1 - math.asinh(math.tan(math.radians(LAT0))) / math.pi) / 2 * n)
    for tx in range(cx - 1, cx + 2):
        for ty in range(cy - 1, cy + 2):
            py = (ty * 256 + np.arange(256) + 0.5) / (n * 256)
            lat = np.degrees(np.arctan(np.sinh(math.pi * (1 - 2 * py))))
            v = np.round((100 + 0.05 * np.radians(lat - LAT0) * RE) * 256) / 256 + 32768
            rgb = np.stack([np.floor(v / 256), np.floor(v) % 256, np.floor((v % 1) * 256)], -1)
            rgb = np.repeat(rgb[:, None, :], 256, 1).astype(np.uint8)
            p = root / "12" / str(tx) / f"{ty}.png"
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(png(rgb, lambda r: r % 3))      # None, Sub and Up filters


@pytest.fixture(scope="module")
def built(tmp_path_factory):
    d = tmp_path_factory.mktemp("prof")
    osm(d / "t.osm")
    terrain(d / "dem")
    main([str(d / "t.osm"), str(d / "t.graph"), "--country", "US", "--elevation", str(d / "dem")])
    main([str(d / "t.osm"), str(d / "flat.graph"), "--country", "US", "--elevation", str(d / "nodem")])
    return Graph(d / "t.graph"), Graph(d / "flat.graph")


def test_curvature_sign_radius_and_direction(built):
    g, _ = built
    assert (g.minor, g.meta["version"], len(g.sec)) == (3, "1.3", 23)
    E, geom = g.edges(), g.rows("GEOMETRY", "<ii")
    curv = np.array([c for (c,) in g.rows("CURVATURE", "<b")])
    assert len(curv) == len(geom)
    arc = [e for e in E if e["way"] == 1]
    fwd = next(e for e in arc if not e["flags"] & 1)
    back = next(e for e in arc if e["flags"] & 1)
    assert fwd["geom_first"] == back["geom_first"] and fwd["geom_count"] == 29
    k = profile.dequant_curvature(curv[fwd["geom_first"]:fwd["geom_first"] + fwd["geom_count"]])
    mid = k[6:23]                                    # away from the way ends, where the arms are cut short
    assert (mid > 0).all() and np.abs(1 / mid - 100).max() < 6      # right-hand, radius 100 m +-6 %
    # the way drawn the other way round (backward edge) reads the same record reversed and negated
    assert fwd["target"] != back["target"]
    south = [e for e in E if e["way"] == 2]
    assert all(e["geom_count"] == 29 for e in south)
    assert (curv[min(e["geom_first"] for e in south):][:29] == 0).all()    # a straight road is code 0


def test_quantization_roundtrip():
    k = np.array([0.0005, 0.001, 0.0102, 0.05, 0.1, 0.5, -0.02, -0.0011])
    r = profile.dequant_curvature(profile.quant_curvature(k))
    assert r[0] == 0 and np.all(np.sign(r[1:]) == np.sign(k[1:]))
    assert np.allclose(np.abs(r[1:5]), np.abs(k[1:5]), rtol=0.04) and abs(r[5]) == pytest.approx(0.1, rel=0.01)
    assert np.allclose(np.abs(r[6:]), np.abs(k[6:]), rtol=0.04)


def test_gradient_steps_follow_travel_direction(built):
    g, _ = built
    E = g.edges()
    first = g.u32s("GRADIENT_INDEX")
    steps = [x for (x,) in g.rows("GRADIENT", "<b")]
    nst = [max(1, (e["length_dm"] + 499) // 500) for e in E]
    assert len(steps) == sum(nst) and first == [sum(nst[:64 * b]) for b in range((len(E) + 63) // 64)]
    off = lambda i: sum(nst[:i])
    for i, e in enumerate(E):
        if e["way"] != 2:
            continue
        s = steps[off(i):off(i) + nst[i]]
        down = g.rows("NODES", "<ii")[e["source"]][0] > g.rows("NODES", "<ii")[e["target"]][0]
        assert nst[i] == 12 and set(s) == {-10 if down else 10}, (s, down)     # -/+ 5 % in 0.5 % units
    assert g.meta["elevation"]["tiles"] == g.meta["elevation"]["requested"] == 1


def test_no_elevation_skips_gradient_cleanly(built):
    _, flat = built
    assert "GRADIENT" not in flat.sec and "GRADIENT_INDEX" not in flat.sec and "CURVATURE" in flat.sec
    assert flat.meta["elevation"] == {"available": False}
