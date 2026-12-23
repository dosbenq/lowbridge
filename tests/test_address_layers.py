"""Address layers (scripts/ww/address_layers.py): the catalogue, and one made-up source through shards and back."""
import json
import lzma
import sqlite3
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))
import address_layers as al  # noqa: E402


def test_catalogue():
    c = al.catalogue()
    ids = {s["id"] for s in c["sources"]}
    assert len(ids) == len(c["sources"]) == len({s["slug"] for s in c["sources"]})
    assert not ids & {s["id"] for s in c["left_out"]}
    for s in c["sources"]:
        assert s["credit"].startswith("Addresses: ") and s["licence"] and s["link"].startswith("https://"), s["id"]
        assert al.BASE + (s["n"] + 1) * al.BLOCK < al.LIMIT
    for never in ("us/id/ada", "us/fl/hillsborough", "us/fl/manatee", "us/mi/muskegon"):
        assert never not in ids


def source(n):
    return {"n": n, "id": f"us/tx/s{n}", "slug": f"tx-s{n}", "name": "S", "state": "TX", "credit": f"Addresses: S{n}", "licence": "l", "link": "https://example.com", "notice": ""}


def test_a_source_is_traceable_and_its_ids_are_its_own(tmp_path):
    rows = al.streets([("5", "MAIN ST", "78701", "AUSTIN", "AUSTIN", 30.27, -97.74), ("7", "MAIN ST", "78701", "AUSTIN", "AUSTIN", 30.2702, -97.7402),
                       ("9", "OAK RD", "88001", "EL PASO", None, 31.76, -106.48)], "TX")
    seen = []
    for n in (0, 69):
        parts = al.shards(rows, source(n), tmp_path / "t.sqlite")
        assert sum(c["address_points"] for c, _ in parts) == 3 and len(parts) == 2
        for c, packed in parts:
            db = sqlite3.connect(tmp_path / "x.sqlite")
            db.close()
            (tmp_path / "x.sqlite").write_bytes(lzma.decompress(packed))
            db = sqlite3.connect(tmp_path / "x.sqlite")
            meta = dict(db.execute("SELECT key, value FROM meta"))
            assert meta["address_source"] == f"us/tx/s{n}" and meta["attribution"] == f"Addresses: S{n}" and meta["format"] == "lowbridge-search"
            assert db.execute("SELECT count(*) FROM place").fetchone()[0] == 0
            ids = [i for (i,) in db.execute("SELECT id FROM addr_street")]
            assert all(al.BASE + n * al.BLOCK < i <= al.BASE + (n + 1) * al.BLOCK for i in ids)
            seen += ids
            db.close()
    assert len(seen) == len(set(seen))


def test_a_source_turned_off_is_not_in_the_manifest(tmp_path, monkeypatch):
    c = {"format_major": 1, "overture_release": "r", "sources": [source(0), source(1) | {"off": True}], "left_out": []}
    monkeypatch.setattr(al, "catalogue", lambda: c)
    (tmp_path / "pack").mkdir()
    (tmp_path / "built").mkdir()
    for s in c["sources"]:
        (tmp_path / "built" / f"{s['slug']}.json").write_text(json.dumps({"slug": s["slug"], "file": "f", "size": 1, "sha256": "", "address_points": 1, "shards": []}))
    al.manifest(tmp_path)
    m = json.loads((tmp_path / "pack" / "manifest.json").read_text())
    assert [s["slug"] for s in m["sources"]] == ["tx-s0"]
    assert "Addresses: S0" in (tmp_path / "pack" / "LICENSES.txt").read_text()


if __name__ == "__main__":
    pytest.main([__file__])
