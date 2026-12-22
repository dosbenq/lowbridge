"""NAV-8: the monthly refresh's decisions (scripts/ww/refresh_us.py): versions, upload plan, size guard, manifest shape, rollback."""
import json
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "ww"))
import refresh_us as R  # noqa: E402


def test_version_numbers():
    assert R.version_for("261215", []) == "us-20261215-v1"
    assert R.version_for("261215", ["us-20261215-v1", "us-20261215-v2", "us-20261115-v7"]) == "us-20261215-v3"
    assert R.version_for("20270115", ["us-20261215-v1"]) == "us-20270115-v1"


def test_upload_plan_skips_unchanged_and_refuses_changed():
    objs = [{"key": "a", "bytes": 10, "sha256": "x"}, {"key": "b", "bytes": 5, "sha256": "y"}]
    plan, new = R.plan_upload(objs, {"a": (10, "x")})
    assert [o["action"] for o in plan] == ["keep", "upload"] and new == 5
    with pytest.raises(SystemExit):
        R.plan_upload(objs, {"a": (10, "other")})


def test_size_guard():
    ok, text = R.size_guard(10.83e9, 2e9, 30)
    assert ok and "12.83 GB after" in text
    ok, _ = R.size_guard(29e9, 2e9, 30)
    assert not ok


def test_drift():
    assert R.drift(110, 100, 0.5) == (pytest.approx(0.1), True)
    assert R.drift(300, 100, 0.5)[1] is False
    assert R.drift(5, 0, 0.5) is None


def test_manifest_is_old_app_compatible():
    m = R.build_manifest("us-20270115-v1", "20261215", [{"id": "us", "coverage": {"type": "MultiPolygon", "coordinates": []}}],
                         {"version": "us-20270115-v1"}, None, {"version": "us-20261215-v1"}, "2027-01-15T00:00:00Z")
    assert m["schema"] == 1 and m["version"] == "20261215"  # `version` stays the basemap folder: tile URLs are built from it
    assert "search" not in m and m["previous"]["version"] == "us-20261215-v1"
    json.dumps(m)


def test_hash_cache(tmp_path):
    f = tmp_path / "f"
    f.write_bytes(b"abc")
    cache = {}
    h = R.sha256_file(f, cache)
    assert h == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" and len(cache) == 1
    assert R.sha256_file(f, cache) == h


def _fake_release(root, version, cells_bytes):
    rel = Path(root) / "releases"
    (rel / version).mkdir(parents=True)
    (rel / version / "world.json").write_text(json.dumps({"data_version": version}))
    return rel


def test_rollback_points_back_and_writes_the_old_manifest(tmp_path, capsys):
    rel = _fake_release(tmp_path, "us-1-v1", 1)
    _fake_release(tmp_path, "us-1-v2", 2)
    (rel / "index.json").write_text(json.dumps({"current": "us-1-v2", "previous": "us-1-v1", "releases": [{"version": "us-1-v1"}, {"version": "us-1-v2"}]}))
    ctx = SimpleNamespace(rel_root=rel)
    R.cmd_rollback(ctx)
    assert json.loads((rel / "index.json").read_text())["current"] == "us-1-v1"
    assert json.loads((rel / "ROLLBACK-world.json").read_text())["data_version"] == "us-1-v1"
    assert "does not" in capsys.readouterr().out  # says it uploads nothing
    with pytest.raises(SystemExit):
        R.cmd_rollback(ctx)  # no earlier release left


def test_prune_lists_only_older_than_previous(tmp_path, capsys):
    rel = tmp_path / "releases"
    rel.mkdir()
    (rel / "index.json").write_text(json.dumps({"current": "c", "previous": "b", "releases": [{"version": v} for v in "abc"]}))
    R.cmd_prune(SimpleNamespace(rel_root=rel))
    out = capsys.readouterr().out
    assert "cells/a/" in out and "cells/b/" not in out and "cells/c/" not in out
