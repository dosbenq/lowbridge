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
                         {"version": "us-20270115-v1"}, {"version": "us-20261215-v1"}, "2027-01-15T00:00:00Z")
    assert m["version"] == "20261215"  # `version` stays the basemap folder: tile URLs are built from it
    assert "search" not in m and m["previous"]["version"] == "us-20261215-v1" and m["layers"] == []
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


# ------------------------------------------------------------------ NAV-8b: layers

def test_manifest_v2_keeps_the_v1_keys_and_mirrors_search():
    layer = {"id": "search-us", "version": "s1", "base": "search/s1/", "main": "search.pmtiles", "bytes": 99}
    m = R.build_manifest("us-1-v1", "20261215", [{"id": "us", "coverage": {}}], {"version": "us-1-v1"}, None, "t", 123, None, [layer])
    assert m["schema"] == 2 and m["version"] == "20261215" and m["basemaps"] and m["cells"]["version"] == "us-1-v1"
    assert m["core"]["bytes"] == 123 and m["layers"][0]["id"] == "search-us"
    assert m["search"] == {"version": "s1", "index": "search/s1/search.pmtiles", "bytes": 99}  # what the merged app reads
    assert "search" not in R.compose_layers(m, [])  # no search layer, no legacy key


def _layer_args(**kw):
    base = dict(cmd="layer-stage", work=None, date="261215", states="delaware", territories=False, jobs=1, version=None, layer_id="speeds",
                layer_dir=None, layer_version="v1", kind="speeds", title="Typical speeds", credit=["Census"], min_app="1.2", depends_on=None,
                hash_layer=False, in_bucket=False, remote_listing=None, bucket_bytes=1_000_000_000, max_bucket_gb=30.0, tool_dir=None, skip="")
    base.update(kw)
    return SimpleNamespace(**base)


def test_layer_stage_and_remove_leave_core_files_alone(tmp_path):
    work = tmp_path / "w"
    rel = work / "releases" / "us-1-v1"
    (rel / "cells").mkdir(parents=True)
    core = rel / "cells" / "hw.pmtiles"
    core.write_bytes(b"core")
    (rel / "world.json").write_text(json.dumps({"schema": 2, "version": "20261215", "basemaps": [], "cells": {"version": "us-1-v1"}, "layers": []}))
    (work / "releases" / "index.json").write_text(json.dumps({"current": "us-1-v1", "previous": None, "releases": [{"version": "us-1-v1"}]}))
    data = tmp_path / "speeds"
    data.mkdir()
    (data / "a.bin").write_bytes(b"1234")
    (data / "b.bin").write_bytes(b"56")
    ctx = R.Ctx(_layer_args(work=str(work), layer_dir=str(data)))
    R.cmd_layer_stage(ctx)
    w = json.loads((rel / "world.json").read_text())
    (lay,) = w["layers"]
    assert lay["id"] == "speeds" and lay["bytes"] == 6 and lay["required"] is False and lay["min_app"] == "1.2" and lay["credits"] == ["Census"]
    assert {f["file"] for f in lay["files"]} == {"a.bin", "b.bin"} and lay["base"] == "layers/speeds/v1/"
    assert core.read_bytes() == b"core" and not (rel / "objects.json").exists()  # no core file or core plan was touched
    assert R.verify_layer(ctx) == []
    (data / "a.bin").write_bytes(b"xxxx")
    assert R.verify_layer(ctx)  # changed after staging: caught
    R.cmd_layer_remove(ctx)
    assert json.loads((rel / "world.json").read_text())["layers"] == []
    assert len(list((rel / "world.history").iterdir())) == 2  # the old manifests are kept


def test_layer_size_guard_refuses(tmp_path):
    work = tmp_path / "w"
    data = tmp_path / "d"
    data.mkdir()
    (data / "a").write_bytes(b"x" * 10)
    ctx = R.Ctx(_layer_args(work=str(work), layer_dir=str(data), bucket_bytes=int(29.99e9), max_bucket_gb=30.0))
    (data / "a").write_bytes(b"x" * 20_000_000)
    with pytest.raises(SystemExit):
        R.cmd_layer_stage(ctx)


def test_search_pack_layer_from_its_manifest(tmp_path):
    d = tmp_path / "pack"
    d.mkdir()
    (d / "search.pmtiles").write_bytes(b"x" * 100)
    (d / "LICENSES.txt").write_bytes(b"licences")
    h = R.sha256_file
    (d / "manifest.json").write_text(json.dumps({"format": "lowbridge-search-shards", "min_zoom": 8, "max_zoom": 13, "attribution": "a", "states": {"x": {}},
        "files": [{"name": "search.pmtiles", "size": 100, "sha256": h(d / "search.pmtiles")}, {"name": "LICENSES.txt", "size": 8, "sha256": h(d / "LICENSES.txt")}]}))
    a = SimpleNamespace(hash_layer=True)
    objs, extra = R.stage_pack_layer(a, str(d), "search/v1/", None)
    assert [o["key"] for o in objs] == ["search/v1/search.pmtiles", "search/v1/LICENSES.txt", "search/v1/manifest.json"]
    assert extra["main"] == "search.pmtiles" and extra["states"] == 1
    (d / "search.pmtiles").write_bytes(b"y" * 100)  # same size, other content
    with pytest.raises(SystemExit):
        R.stage_pack_layer(a, str(d), "search/v1/", None)


# ---- NAV-12b: the town table check stops the update

GOOD = "roads: 5540000 town and 4000000 country in both, 122 town only in the engine, 0 only in the table"
BAD = "roads: 5540000 town and 4000000 country in both, 122 town only in the engine, 7 only in the table"


def test_towns_problem_decides():
    assert R.towns_problem(0, GOOD) is None  # a town the table lacks is harmless
    assert "7 roads" in R.towns_problem(0, BAD)  # country called a town can lose the best route
    assert "exit 1" in R.towns_problem(1, "no town squares in this file")
    assert "nothing readable" in R.towns_problem(0, "")


def test_the_timed_road_list_is_made_from_the_filtered_extracts():
    assert R.STAGES.index("timed") == R.STAGES.index("osm") + 1
    assert R.iso_date("261215") == R.iso_date("20261215") == "2026-12-15"


def test_towns_stage_is_in_the_pipeline_after_highways():
    assert R.STAGES.index("towns") == R.STAGES.index("highways") + 1 < R.STAGES.index("pack")


def _towns_ctx(tmp_path):
    import lzma
    tool, rel = tmp_path / "tool", tmp_path / "rel"
    tool.mkdir(); rel.mkdir()
    (rel / "us-highways.lbsk.xz").write_bytes(lzma.compress(b"skeleton"))
    return SimpleNamespace(tool=tool, release=rel, a=SimpleNamespace(towns_inside=None))


def _fake_run(towns_out, towns_rc=0):
    calls = []

    def run(cmd, **kw):
        calls.append(cmd)
        if len(calls) == 1:
            return SimpleNamespace(returncode=0)  # the whole graph
        return SimpleNamespace(returncode=towns_rc, stdout=towns_out, stderr="")
    return run, calls


def test_failing_town_table_stops_the_update(tmp_path, monkeypatch):
    monkeypatch.setenv("LB_CELLS_TOOL", "/fake/lowbridge-cells")
    ctx = _towns_ctx(tmp_path)
    run, calls = _fake_run(BAD)
    monkeypatch.setattr(R.subprocess, "run", run)
    with pytest.raises(SystemExit) as e:
        R.stage_towns(ctx, {})
    assert "update stopped" in str(e.value) and "7 roads" in str(e.value)
    assert calls[1][:2] == ["/fake/lowbridge-cells", "towns"]
    assert not (ctx.tool / "towns-skeleton.lbsk").exists()  # the temporary files are removed


def test_nonzero_exit_of_the_check_stops_the_update(tmp_path, monkeypatch):
    monkeypatch.setenv("LB_CELLS_TOOL", "/fake/lowbridge-cells")
    run, _ = _fake_run("no town squares in this file", towns_rc=1)
    monkeypatch.setattr(R.subprocess, "run", run)
    with pytest.raises(SystemExit) as e:
        R.stage_towns(_towns_ctx(tmp_path), {})
    assert "update stopped" in str(e.value)


def test_passing_town_table_lets_the_update_go_on(tmp_path, monkeypatch):
    monkeypatch.setenv("LB_CELLS_TOOL", "/fake/lowbridge-cells")
    run, _ = _fake_run(GOOD)
    monkeypatch.setattr(R.subprocess, "run", run)
    R.stage_towns(_towns_ctx(tmp_path), {})  # no exception
