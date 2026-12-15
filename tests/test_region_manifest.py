"""Compressed region files (#183): app/scripts/make_region_manifest.py writes .xz copies the app's Compression framework decodes."""
import hashlib
import json
import lzma
import random
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "app/scripts"
FIXTURE = Path(__file__).resolve().parents[1] / "app/Regions/Tests/LowbridgeRegionsTests/Fixtures/sample.bin.xz"


@pytest.fixture
def mrm(monkeypatch):
    monkeypatch.syspath_prepend(str(SCRIPTS))
    import make_region_manifest
    return make_region_manifest


def sample() -> bytes:
    r = random.Random(183)
    block = r.randbytes(20000)
    return b"".join(block[i % 7:] + bytes([i % 256]) * 50 for i in range(150))


def test_swift_fixture_is_xz_of_the_recipe_the_swift_tests_describe():
    data = sample()
    assert len(data) == 3_007_056
    assert hashlib.sha256(data).hexdigest() == "485609499765ae9e26c681ad3922892aef7f6ba28ed31238ecf3e3a4c0d87b32"
    assert lzma.decompress(FIXTURE.read_bytes()) == data


def test_compress_xz_roundtrips_and_is_a_single_crc64_xz_stream(mrm, tmp_path):
    src, dst = tmp_path / "f.bin", tmp_path / "f.bin.xz"
    src.write_bytes(sample())
    mrm.compress_xz(src, dst, 6)
    raw = dst.read_bytes()
    assert raw[:6] == b"\xfd7zXZ\x00"
    assert lzma.decompress(raw) == src.read_bytes()
    assert mrm.sha256_of_xz(dst) == hashlib.sha256(src.read_bytes()).hexdigest()
    assert len(raw) < src.stat().st_size / 20
    before = dst.stat().st_mtime_ns
    mrm.compress_xz(src, dst, 6)  # up to date: not rewritten
    assert dst.stat().st_mtime_ns == before


def test_truncated_xz_is_detected(mrm, tmp_path):
    src, dst = tmp_path / "f.bin", tmp_path / "f.bin.xz"
    src.write_bytes(sample())
    mrm.compress_xz(src, dst, 6)
    dst.write_bytes(dst.read_bytes()[:-20])
    with pytest.raises(Exception):
        mrm.sha256_of_xz(dst)


def test_manifest_has_compressed_variants_for_graph_and_search_only(mrm, tmp_path, monkeypatch):
    data = tmp_path / "data"
    (data / "d").mkdir(parents=True)
    for n, content in {"g": sample(), "s": sample()[::-1], "t": b"tiles" * 100, "r": b"terrain" * 100}.items():
        (data / "d" / n).write_bytes(content)
    monkeypatch.setattr(mrm, "ROOT", tmp_path)
    out = tmp_path / "serve"
    argv = ["x", "--version", "1.2.3", "--out", str(out)] + [a for r, n in [("graph", "g"), ("search", "s"), ("tiles", "t"), ("terrain", "r")] for a in ("--source", f"{r}=d/{n}")]
    monkeypatch.setattr(sys, "argv", argv)
    mrm.main()
    m = json.loads((out / "manifest.json").read_text())
    assert (m["version"], m["minor"]) == (1, 1)
    files = {f["role"]: f for f in m["regions"][0]["files"]}
    for role in ("graph", "search"):
        f = files[role]
        assert f["encoding"] == "xz" and f["compressed_url"] == f["name"] + ".xz"
        xz = out / f["compressed_url"]
        assert f["compressed_size"] == xz.stat().st_size and f["compressed_sha256"] == hashlib.sha256(xz.read_bytes()).hexdigest()
        assert f["sha256"] == hashlib.sha256(lzma.decompress(xz.read_bytes())).hexdigest() and f["size"] == len(lzma.decompress(xz.read_bytes()))
    for role in ("tiles", "terrain"):
        assert "encoding" not in files[role]
    # --compress none leaves a v1.0 style entry
    monkeypatch.setattr(sys, "argv", argv + ["--compress", "none"])
    mrm.main()
    assert all("encoding" not in f for f in json.loads((out / "manifest.json").read_text())["regions"][0]["files"])


def test_rerun_with_other_sources_rewrites_the_xz_instead_of_reusing_a_stale_one(mrm, tmp_path, monkeypatch):
    data = tmp_path / "data"
    (data / "d").mkdir(parents=True)
    (data / "d" / "g1").write_bytes(sample())
    (data / "d" / "g2").write_bytes(sample()[::-1])
    monkeypatch.setattr(mrm, "ROOT", tmp_path)
    out = tmp_path / "serve"

    def run(src, *extra):
        monkeypatch.setattr(sys, "argv", ["x", "--version", "1", "--out", str(out), "--compress", "graph", "--source", f"graph=d/{src}",
                                           "--source", "search=d/none", "--source", "tiles=d/none", "--source", "terrain=d/none", *extra])
        mrm.main()
        return {f["role"]: f for f in json.loads((out / "manifest.json").read_text())["regions"][0]["files"]}["graph"]

    a = run("g1")
    b = run("g2")  # same --out and name, other bytes: the old .xz is stale
    assert a["sha256"] != b["sha256"]
    assert hashlib.sha256(lzma.decompress((out / b["compressed_url"]).read_bytes())).hexdigest() == b["sha256"]
    c = run("g2", "--preset", "9")  # same content: kept, whatever the preset
    assert c["compressed_sha256"] == b["compressed_sha256"]
    (out / b["compressed_url"]).write_bytes(b"not xz")  # damaged: rewritten
    d = run("g2")
    assert d["compressed_sha256"] == b["compressed_sha256"]
