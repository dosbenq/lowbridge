#!/usr/bin/env python3
"""NAV-8 (#300, WW-15): refresh the US data in one command, into a staged release. It never uploads.

  python3 scripts/ww/refresh_us.py plan    --work data/nav8/refresh --date 261215 --states delaware,district-of-columbia   # dry run
  python3 scripts/ww/refresh_us.py run     --work data/nav8/refresh --date 261215 [--states ...|all] [--territories]
  python3 scripts/ww/refresh_us.py verify  --work data/nav8/refresh [--version us-20261215-v1]
  python3 scripts/ww/refresh_us.py status  --work data/nav8/refresh
  python3 scripts/ww/refresh_us.py rollback --work data/nav8/refresh
  python3 scripts/ww/refresh_us.py prune   --work data/nav8/refresh            # lists what a cleanup would remove; removes nothing

Stages, in order (each is skipped when its marker file is there, and each tool resumes its own half-finished work, so a stopped run is
started again with the same command):
  osm        scripts/ww/us_cells.py fetch        Geofabrik extracts of one date, filtered, downloads deleted
  scc        scripts/ww/us_cells.py scc          the one national decision (largest road network, islands kept)
  cells      scripts/ww/us_cells.py cells        one zoom-6 block at a time
  index      scripts/ww/us_cells.py index        cells.json and the border check
  components scripts/ww/cell_components.py      cell-components.json (bundled into the app, not uploaded)
  pack       scripts/ww/pack_cells.py            local/mid/hw.pmtiles + cells.json
  search     reference only                      the sharded search set built by the search pipeline (NOT rebuilt here): checked and hashed
  basemap    reference or scripts/ww/publish_basemap.sh   a basemap build that already exists is referenced; --new-basemap-build cuts one
  manifest   this file                           world.json, written LAST, after every object is hashed and the size guard has passed

A release lives in <work>/releases/<version>/ and holds objects.json (every bucket key, local file, bytes, sha256, and whether the bucket
already has it), world.json, and for the owner an upload-plan.txt. <work>/releases/index.json says which release is current and which
was before it. The current pointer moves only when verify passes, so an interrupted run leaves the live version untouched.

Credentials are never read here. The upload is a separate, owner-approved step (scripts/ww/publish_cells.sh style) and is not part of this file.
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))

STAGES = ("osm", "scc", "cells", "index", "components", "pack", "search", "basemap", "manifest")
TERRITORIES = ("puerto-rico", "us-virgin-islands")
STATES = """alabama alaska arizona arkansas california colorado connecticut delaware district-of-columbia florida georgia hawaii idaho
illinois indiana iowa kansas kentucky louisiana maine maryland massachusetts michigan minnesota mississippi missouri montana nebraska
nevada new-hampshire new-jersey new-mexico new-york north-carolina north-dakota ohio oklahoma oregon pennsylvania rhode-island
south-carolina south-dakota tennessee texas utah vermont virginia washington west-virginia wisconsin wyoming""".split()
R2_STORAGE_USD_PER_GB_MONTH = 0.015  # Cloudflare R2 standard storage; egress is free. Check the current price before quoting it.
R2_FREE_GB = 10.0  # the free tier's monthly storage; requests (1 M writes, 10 M reads a month free) are not estimated here


# ------------------------------------------------------------------ pure helpers (tested in tests/test_refresh_us.py)

def sha256_file(path, cache=None):
    """sha256 of a file; `cache` (a dict persisted by the caller) is keyed by path, size and mtime so a rerun does not rehash 2 GB."""
    p = Path(path)
    st = p.stat()
    key = f"{p}|{st.st_size}|{int(st.st_mtime)}"
    if cache is not None and key in cache:
        return cache[key]
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    if cache is not None:
        cache[key] = h.hexdigest()
    return h.hexdigest()


def version_for(date, existing=()):
    """`us-<yyyymmdd>-v<n>`, n one higher than any release of that date already staged. `date` is Geofabrik's yymmdd."""
    day = "20" + date if len(date) == 6 else date
    n = 1 + max([int(v.rsplit("-v", 1)[1]) for v in existing if v.startswith(f"us-{day}-v")] or [0])
    return f"us-{day}-v{n}"


def plan_upload(objects, remote):
    """Mark each object `new` or `kept`. `remote` maps bucket key to (bytes, sha256) of what the bucket already holds (the previous
    release's objects, or a listing). The same key and sha256 is skipped; the same key with another sha256 is refused: published files
    are immutable under their version folder."""
    out, new_bytes = [], 0
    for o in objects:
        have = remote.get(o["key"])
        if have is None:
            out.append({**o, "action": "upload"})
            new_bytes += o["bytes"]
        elif have[1] == o["sha256"]:
            out.append({**o, "action": "keep"})
        else:
            raise SystemExit(f"{o['key']} is in the bucket with different content; publish under a new version")
    return out, new_bytes


def size_guard(bucket_bytes, new_bytes, limit_gb):
    """(ok, text). The bucket after the upload must stay at or under limit_gb (decimal GB, as the bucket page counts)."""
    after = bucket_bytes + new_bytes
    cost = max(0.0, after / 1e9 - R2_FREE_GB) * R2_STORAGE_USD_PER_GB_MONTH
    text = (f"bucket: {bucket_bytes / 1e9:.2f} GB now, +{new_bytes / 1e9:.2f} GB new, {after / 1e9:.2f} GB after (limit {limit_gb:g} GB); "
            f"about ${cost:.2f} a month for storage beyond the {R2_FREE_GB:g} GB free, at ${R2_STORAGE_USD_PER_GB_MONTH}/GB-month; no egress charge")
    return after <= limit_gb * 1e9, text


def drift(new, old, limit):
    """Relative change of a size; None when there is nothing to compare. `limit` 0.5 means 50 %."""
    if not old:
        return None
    d = (new - old) / old
    return d, abs(d) <= limit


def build_manifest(version, planet_build, basemaps, cells, search, previous, released_at):
    """world.json. Schema 1 stays what WorldManifest decodes (unknown keys are ignored by older apps): `version` is still the basemap's
    folder, because the map's tile URLs are built from it; the data set is described by `cells` and `search`."""
    m = {"schema": 1, "version": planet_build, "planet_build": planet_build, "data_version": version, "released_at": released_at,
         "basemaps": basemaps, "cells": cells}
    if search:
        m["search"] = search
    if previous:
        m["previous"] = previous
    return m


def read_index(rel_dir):
    p = Path(rel_dir) / "index.json"
    return json.loads(p.read_text()) if p.exists() else {"current": None, "previous": None, "releases": []}


def write_atomic(path, text):
    p = Path(path)
    tmp = p.with_name(p.name + ".part")
    tmp.write_text(text)
    tmp.replace(p)


# ------------------------------------------------------------------ the pipeline

def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


class Ctx:
    def __init__(self, a):
        self.a = a
        self.work = Path(a.work)
        self.rel_root = self.work / "releases"
        # us_cells.py's own work folder (filt, index, scc, cells, ...); --tool-dir adopts one built earlier (WW-20's data/ww20)
        self.tool = Path(a.tool_dir) if a.tool_dir else self.work / "tool"
        self.marks = None  # set once the version is known
        states = list(STATES) if a.states in (None, "all") else a.states.split(",")
        if a.territories:
            states += [t for t in TERRITORIES if t not in states]
        bad = [s for s in states if s not in STATES and s not in TERRITORIES]
        if bad:
            raise SystemExit(f"unknown state or territory: {bad}")
        self.states = states
        idx = read_index(self.rel_root)
        done = [r["version"] for r in idx["releases"]]
        cfg = self.work / "config.json"
        started = json.loads(cfg.read_text()).get("version") if cfg.exists() else None
        if getattr(a, "version", None):
            self.version = a.version
        elif a.cmd in ("plan", "run"):  # an interrupted run keeps its version; a finished one is followed by the next
            self.version = started if started and started not in done else version_for(a.date, done)
        else:
            self.version = idx["current"]
        self.release = self.rel_root / (self.version or "none")
        self.marks = self.work / "stages" / (self.version or "none")
        self.jobs = str(a.jobs)

    def fingerprint(self):
        return {"date": self.a.date, "states": sorted(self.states)}

    def config(self):
        return {**self.fingerprint(), "version": self.version}

    def check_fingerprint(self):
        f = self.work / "config.json"
        if f.exists() and {k: v for k, v in json.loads(f.read_text()).items() if k != "version"} != self.fingerprint():
            raise SystemExit(f"{f} was made for other states or another date; use a new --work folder")

    def done(self, stage):
        return stage in self.a.skip.split(",") or (self.marks / f"{stage}.json").exists()

    def mark(self, stage, seconds):
        self.marks.mkdir(parents=True, exist_ok=True)
        (self.marks / f"{stage}.json").write_text(json.dumps({"seconds": round(seconds), "version": self.version, "at": time.strftime("%Y-%m-%dT%H:%M:%S")}))

    def commands(self):
        w, t, r = str(self.tool), str(self.tool), str(self.release)
        uc = "scripts/ww/us_cells.py"
        st = ",".join(self.states)
        return {
            "osm": ["uv", "run", "python", uc, "fetch", "--work", w, "--states", st, "--jobs", self.jobs],
            "scc": ["uv", "run", "python", uc, "scc", "--work", w, "--states", st, "--jobs", self.jobs],
            "cells": ["uv", "run", "--with", "timezonefinder", "python", uc, "cells", "--work", w, "--jobs", self.jobs],
            "index": ["uv", "run", "python", uc, "index", "--work", w],
            "components": ["uv", "run", "--with", "scipy", "python", "scripts/ww/cell_components.py", f"{t}/cells", f"{r}/cell-components.json"],
            "pack": ["uv", "run", "--with", "pmtiles", "python", "scripts/ww/pack_cells.py", f"{t}/cells", f"{r}/cells"],
        }


def search_entry(ctx, cache):
    """The sharded search set is built elsewhere (NAV-4's pipeline; data/ussearch/out-us on the Mac that built it). Here it is only
    checked against its own shards.json and referenced from the manifest, so a refresh never rebuilds or re-uploads it."""
    d = Path(ctx.a.search_dir)
    f = d / "shards.json"
    if not f.exists():
        raise SystemExit(f"no {f}: build the search shards first (not done by this script), or pass --search-dir")
    meta = json.loads(f.read_text())
    bad, total = [], 0
    for s in meta["shards"]:
        p = d / "shards" / str(s["z"]) / str(s["x"]) / f"{s['y']}.search.sqlite.xz"
        if not p.exists() or p.stat().st_size != s["size"]:
            bad.append(str(p.relative_to(d)))
        total += s["size"]
    if bad:
        raise SystemExit(f"{len(bad)} search shards missing or the wrong size, first: {bad[:3]}")
    if ctx.a.hash_search:
        for s in meta["shards"]:
            p = d / "shards" / str(s["z"]) / str(s["x"]) / f"{s['y']}.search.sqlite.xz"
            if sha256_file(p, cache) != s["sha256"]:
                raise SystemExit(f"{p.name}: sha256 differs from shards.json")
    ctx.search_objects = [{"key": f"search/{ctx.a.search_version}/shards/{x['z']}/{x['x']}/{x['y']}.search.sqlite.xz",
                           "path": str(d / "shards" / str(x["z"]) / str(x["x"]) / f"{x['y']}.search.sqlite.xz"), "bytes": x["size"], "sha256": x["sha256"]}
                          for x in meta["shards"]]
    return {"version": ctx.a.search_version, "index": f"search/{ctx.a.search_version}/shards.json", "path": str(f),
            "bytes": total, "shards": len(meta["shards"]), "min_zoom": meta["min_zoom"], "max_zoom": meta["max_zoom"],
            "sha256": sha256_file(f, cache), "states": len(meta["states"])}


def basemap_entries(ctx):
    """The basemap is a separate 8 GB step on its own schedule (publish_basemap.sh). A refresh references the build already published,
    from that build's own world.json, unless --new-basemap-build says one was cut."""
    build = ctx.a.basemap_build
    mf = Path(ctx.a.basemap_manifest or f"data/ww1/{build}/world.json")
    if not mf.exists():
        raise SystemExit(f"no {mf}: run scripts/ww/publish_basemap.sh for build {build} first, or pass --basemap-manifest")
    m = json.loads(mf.read_text())
    return m["planet_build"], m["basemaps"]


def stage_manifest(ctx, cache):
    cells_dir = ctx.release / "cells"
    idx = json.loads((cells_dir / "cells.json").read_text())
    objs = []
    for name in ("local.pmtiles", "mid.pmtiles", "hw.pmtiles", "cells.json"):
        p = cells_dir / name
        if p.exists():
            objs.append({"key": f"cells/{ctx.version}/{name}", "path": str(p), "bytes": p.stat().st_size, "sha256": sha256_file(p, cache)})
    cells_entry = {"version": ctx.version, "base": f"cells/{ctx.version}/", "format_major": idx["format_major"], "osm_date": idx["graph"]["osm_date"],
                   "cells": len(idx["cells"]), "nodes": idx["graph"]["nodes"], "edges": idx["graph"]["edges"],
                   "files": [{"file": o["key"].rsplit("/", 1)[1], "bytes": o["bytes"], "sha256": o["sha256"]} for o in objs],
                   "states": ctx.states}
    comp = ctx.release / "cell-components.json"
    if comp.exists():
        cells_entry["components_sha256"] = sha256_file(comp, cache)
    planet, basemaps = basemap_entries(ctx)
    for b in basemaps:  # the basemap file is already in the bucket (or published by its own script): kept, never re-uploaded here
        if b.get("file"):
            objs.append({"key": b["file"], "path": None, "bytes": b["bytes"], "sha256": b["sha256"]})
    search = None
    if not ctx.a.no_search:
        search = search_entry(ctx, cache)
        objs.append({"key": search["index"], "path": search["path"], "bytes": Path(search["path"]).stat().st_size, "sha256": search["sha256"]})
        objs += ctx.search_objects
        search = {k: v for k, v in search.items() if k != "path"}
    idxfile = read_index(ctx.rel_root)
    base = idxfile["current"] if idxfile["current"] != ctx.version else idxfile["previous"]  # a rerun of this version compares with the one before it
    prev = next((r for r in idxfile["releases"] if r["version"] == base), None)
    remote = {}
    if prev:
        remote = {o["key"]: (o["bytes"], o["sha256"]) for o in json.loads((ctx.rel_root / prev["version"] / "objects.json").read_text())["objects"]}
    for line in (Path(ctx.a.remote_listing).read_text().splitlines() if ctx.a.remote_listing else []):
        k, b, h = line.split("\t")
        remote[k] = (int(b), h)
    for o in objs:  # the basemap is live (it is what the app reads today); search only if the caller says it is uploaded
        if o["key"] not in remote and (o["path"] is None or (ctx.a.search_in_bucket and o["key"].startswith("search/"))):
            remote[o["key"]] = (o["bytes"], o["sha256"])
    objs, new_bytes = plan_upload(objs, remote)
    bucket_now = ctx.a.bucket_bytes if ctx.a.bucket_bytes is not None else (prev or {}).get("bucket_bytes_after", 0)
    ok, text = size_guard(bucket_now, new_bytes, ctx.a.max_bucket_gb)
    log(text)
    if not ok:
        raise SystemExit("over the bucket limit: no manifest written")
    old_cells = (prev or {}).get("cells_bytes")
    cells_bytes = sum(o["bytes"] for o in objs if o["key"].startswith("cells/"))
    if old_cells and ctx.a.max_drift is not None:
        d = drift(cells_bytes, old_cells, ctx.a.max_drift)
        log(f"cells size {cells_bytes / 1e6:.1f} MB against {old_cells / 1e6:.1f} MB in {prev['version']}: {d[0] * 100:+.1f} %")
        if not d[1] and not ctx.a.accept_drift:
            raise SystemExit(f"cells changed by more than {ctx.a.max_drift * 100:.0f} %: look at the build, or pass --accept-drift")
    previous = {"version": prev["version"], "cells": prev["version"]} if prev else None
    manifest = build_manifest(ctx.version, planet, basemaps, cells_entry, search, previous, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    ctx.release.mkdir(parents=True, exist_ok=True)
    write_atomic(ctx.release / "objects.json", json.dumps({"version": ctx.version, "objects": objs, "new_bytes": new_bytes, "bucket_bytes_before": bucket_now,
                                                           "bucket_bytes_after": bucket_now + new_bytes}, indent=1))
    plan = [f"# Upload plan for {ctx.version}. The pipeline never uploads: the owner approves, then uploads in this order, world.json last."]
    plan += [f"{o['action']:7s} {o['key']}  {o['bytes']}  {o['sha256'][:12]}" for o in objs]
    plan += ["upload world.json  (Cache-Control: public, max-age=300)"]
    write_atomic(ctx.release / "upload-plan.txt", "\n".join(plan) + "\n")
    write_atomic(ctx.release / "world.json", json.dumps(manifest, separators=(",", ":")))  # LAST
    return {"cells_bytes": cells_bytes, "new_bytes": new_bytes, "bucket_bytes_after": bucket_now + new_bytes}


def cmd_plan_or_run(ctx):
    ctx.check_fingerprint()
    cmds = ctx.commands()
    log(f"release {ctx.version}: {len(ctx.states)} states, OSM date {ctx.a.date}, work {ctx.work}")
    for s in STAGES:
        state = "done" if ctx.done(s) else "todo"
        shown = " ".join(cmds[s]) if s in cmds else {"search": f"check {ctx.a.search_dir} (reference, not rebuilt)", "basemap": f"reference build {ctx.a.basemap_build}",
                                                    "manifest": "hash objects, size guard, write world.json last"}[s]
        print(f"  {s:11s} {state}  {shown}")
    if ctx.a.cmd == "plan":
        return
    ctx.work.mkdir(parents=True, exist_ok=True)
    (ctx.work / "config.json").write_text(json.dumps(ctx.config()))
    ctx.release.mkdir(parents=True, exist_ok=True)
    cache_file = ctx.work / "hashcache.json"
    cache = json.loads(cache_file.read_text()) if cache_file.exists() else {}
    env = {**os.environ, "LB_MIN_FREE_GB": str(ctx.a.min_free_gb)}
    stats = {}
    for s in STAGES:
        if ctx.done(s):
            continue
        t0 = time.time()
        log(f"stage {s}")
        if s in cmds:
            if subprocess.run(cmds[s], cwd=ROOT, env=env).returncode:
                raise SystemExit(f"stage {s} failed; fix it and run the same command again")
        elif s == "manifest":
            stats = stage_manifest(ctx, cache)
        elif s == "search" and not ctx.a.no_search:
            search_entry(ctx, cache)
        elif s == "basemap":
            basemap_entries(ctx)
        ctx.mark(s, time.time() - t0)
        cache_file.write_text(json.dumps(cache))
    problems = verify(ctx, cache)
    if problems:
        raise SystemExit("verify failed:\n  " + "\n  ".join(problems))
    idx = read_index(ctx.rel_root)
    if ctx.version not in [r["version"] for r in idx["releases"]]:
        idx["releases"].append({"version": ctx.version, **stats})
    else:
        idx["releases"] = [{**r, **stats} if r["version"] == ctx.version else r for r in idx["releases"]]
    if idx["current"] != ctx.version:
        idx["previous"] = idx["current"]
    idx["current"] = ctx.version
    write_atomic(ctx.rel_root / "index.json", json.dumps(idx, indent=1))
    log(f"release {ctx.version} staged and verified; the current pointer now names it. Nothing was uploaded: see {ctx.release / 'upload-plan.txt'}")


def verify(ctx, cache=None):
    cache = {} if cache is None else cache
    probs = []
    rel = ctx.release
    for f in ("world.json", "objects.json"):
        if not (rel / f).exists():
            return [f"{rel / f} missing: the release is not complete"]
    m = json.loads((rel / "world.json").read_text())
    objs = json.loads((rel / "objects.json").read_text())["objects"]
    for k in ("schema", "version", "basemaps", "cells"):
        if k not in m:
            probs.append(f"world.json has no {k}")
    for b in m.get("basemaps", []):  # what the app's WorldManifest needs
        if not {"id", "coverage"} <= set(b):
            probs.append(f"basemap {b.get('id')} lacks id or coverage")
    for o in objs:
        if o["path"] is None:
            continue
        p = Path(o["path"])
        if not p.exists():
            probs.append(f"{o['key']}: {p} missing")
        elif p.stat().st_size != o["bytes"]:
            probs.append(f"{o['key']}: {p.stat().st_size} bytes, expected {o['bytes']}")
        elif sha256_file(p, cache) != o["sha256"]:
            probs.append(f"{o['key']}: sha256 differs")
    ci = json.loads((rel / "cells" / "cells.json").read_text())
    if len(ci["cells"]) != m["cells"]["cells"]:
        probs.append("cells.json cell count differs from world.json")
    b = ctx.tool / "cells" / "borders.json"
    if b.exists():
        bs = json.loads(b.read_text())
        if bs.get("border_edges_without_target_cell") or bs.get("target_nodes_missing"):
            probs.append(f"border check: {bs}")
    try:
        import pmtiles.reader  # noqa: F401  (only to open the packed files when the package is there)
    except ImportError:
        pass
    for lvl in ("local", "mid", "hw"):
        n = sum(1 for c in ci["cells"] if c["level"] == lvl)
        if n and not (rel / "cells" / f"{lvl}.pmtiles").exists():
            probs.append(f"{lvl}.pmtiles missing for {n} cells")
    return probs


def cmd_verify(ctx):
    probs = verify(ctx)
    if probs:
        raise SystemExit("verify failed:\n  " + "\n  ".join(probs))
    print(f"{ctx.version}: all objects match objects.json and world.json")


def cmd_status(ctx):
    idx = read_index(ctx.rel_root)
    print(f"current: {idx['current']}   previous: {idx['previous']}")
    for r in idx["releases"]:
        print(f"  {r['version']}  cells {r.get('cells_bytes', 0) / 1e6:.1f} MB  new {r.get('new_bytes', 0) / 1e6:.1f} MB  bucket after {r.get('bucket_bytes_after', 0) / 1e9:.2f} GB")


def cmd_rollback(ctx):
    """Point back at the previous release. The live version changes only when the owner puts that release's world.json in the bucket,
    which is why the file is copied to <work>/releases/ROLLBACK-world.json and the command is printed, not run. The previous release's
    cells stay in the bucket for one cycle, so nothing else has to be uploaded."""
    idx = read_index(ctx.rel_root)
    if not idx["previous"]:
        raise SystemExit("there is no previous release")
    prev = ctx.rel_root / idx["previous"] / "world.json"
    if not prev.exists():
        raise SystemExit(f"{prev} is missing")
    shutil.copyfile(prev, ctx.rel_root / "ROLLBACK-world.json")
    idx["current"], idx["previous"] = idx["previous"], None
    write_atomic(ctx.rel_root / "index.json", json.dumps(idx, indent=1))
    print(f"current is now {idx['current']}. To make it live, upload {ctx.rel_root / 'ROLLBACK-world.json'} as world.json "
          f"(Cache-Control: public, max-age=300). The owner does this; this script does not.")


def cmd_prune(ctx):
    """Only lists. A release older than the previous one is no longer needed in the bucket; the owner deletes them."""
    idx = read_index(ctx.rel_root)
    keep = {idx["current"], idx["previous"]}
    old = [r["version"] for r in idx["releases"] if r["version"] not in keep]
    print("keep:", sorted(k for k in keep if k))
    for v in old:
        print(f"  prune cells/{v}/  (and any search or basemap object no kept release names)")
    if not old:
        print("  nothing older than the previous release")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("cmd", choices=["plan", "run", "verify", "status", "rollback", "prune"])
    p.add_argument("--work", required=True)
    p.add_argument("--date", default="261215", help="Geofabrik extract date, yymmdd")
    p.add_argument("--states", help="comma list, or all (default all)")
    p.add_argument("--territories", action="store_true", help="add Puerto Rico and the US Virgin Islands")
    p.add_argument("--jobs", type=int, default=2)
    p.add_argument("--tool-dir", help="adopt an existing us_cells.py work folder instead of <work>/tool")
    p.add_argument("--skip", default="", help="comma list of stages to treat as done (with --tool-dir, for data built before this script)")
    p.add_argument("--version")
    p.add_argument("--search-dir", default="data/ussearch/out-us")
    p.add_argument("--search-version", default="us-20261217-v1")
    p.add_argument("--hash-search", action="store_true", help="hash every search shard against shards.json (about 2 GB read)")
    p.add_argument("--no-search", action="store_true")
    p.add_argument("--search-in-bucket", action="store_true", help="the search shards are already uploaded under --search-version (not known today)")
    p.add_argument("--basemap-build", default="20261215")
    p.add_argument("--basemap-manifest")
    p.add_argument("--bucket-bytes", type=int, help="what the bucket holds now (default: from the previous release)")
    p.add_argument("--max-bucket-gb", type=float, default=30.0)
    p.add_argument("--remote-listing", help="file of key<TAB>bytes<TAB>sha256 lines for what the bucket holds")
    p.add_argument("--max-drift", type=float, default=0.5)
    p.add_argument("--accept-drift", action="store_true")
    p.add_argument("--min-free-gb", type=float, default=25.0)
    a = p.parse_args()
    ctx = Ctx(a)
    {"plan": cmd_plan_or_run, "run": cmd_plan_or_run, "verify": cmd_verify, "status": cmd_status, "rollback": cmd_rollback, "prune": cmd_prune}[a.cmd](ctx)


if __name__ == "__main__":
    main()
