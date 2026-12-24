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
  highways   scripts/ww/highway_skeleton.py     us-highways.lbsk.xz (bundled into the app, not uploaded; needs the Swift toolchain)
  towns      whole_from_cells.py + lowbridge-cells towns   checks the skeleton's town table against every road of the cells; STOPS the update if the
                                                 table calls any road's square a town that the engine says is country (NAV-12b; see towns_problem)
  pack       scripts/ww/pack_cells.py            local/mid/hw.pmtiles + cells.json
  basemap    reference or scripts/ww/publish_basemap.sh   a basemap build that already exists is referenced; --new-basemap-build cuts one
  manifest   this file                           world.json, written LAST, after every object is hashed and the size guard has passed

Layers (NAV-8b): the core (basemap + routing cells + place list) is what navigation needs and must stay under the free tier. Everything else is
an optional layer with its own files, version and manifest entry; changing a layer never touches a core file:
  layer-stage  --layer-id search-us --layer-dir <pack dir | https folder of a published pack> --layer-version us-20261217-v1 [--kind --title --credit --min-app --depends-on]
  layer-remove --layer-id ID       drops the entry from world.json and lists the keys the owner may then delete (nothing is deleted here)
  layers                            what the staged world.json offers

A release lives in <work>/releases/<version>/ and holds objects.json (every bucket key, local file, bytes, sha256, and whether the bucket
already has it), world.json, and for the owner an upload-plan.txt. <work>/releases/index.json says which release is current and which
was before it. The current pointer moves only when verify passes, so an interrupted run leaves the live version untouched.

Credentials are never read here. The upload is a separate, owner-approved step (scripts/ww/publish_cells.sh style) and is not part of this file.
"""
import argparse
import hashlib
import json
import lzma
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ww"))

STAGES = ("osm", "timed", "scc", "cells", "index", "components", "highways", "towns", "pack", "basemap", "manifest")  # core only; layers have their own commands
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


def iso_date(date):
    """Geofabrik's yymmdd (or yyyymmdd) as yyyy-mm-dd."""
    d = "20" + date if len(date) == 6 else date
    return f"{d[:4]}-{d[4:6]}-{d[6:]}"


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


def build_manifest(version, planet_build, basemaps, cells, previous, released_at, core_bytes=None, places=None, layers=()):
    """world.json, schema 2. The schema 1 keys stay what they were (the merged app reads them, and ignores the rest): `version` is the
    basemap's folder because the map's tile URLs are built from it, `basemaps` and `cells` carry the core's files, and the top-level
    `search` mirrors the `search-us` layer. New: `core` (what navigation needs, its total size) and `layers` (optional, each its own files)."""
    m = {"schema": 2, "version": planet_build, "planet_build": planet_build, "data_version": version, "released_at": released_at,
         "core": {"version": version, "bytes": core_bytes, "cells_version": cells["version"]},
         "basemaps": basemaps, "cells": cells}
    if places:
        m["core"]["places"] = places
    if previous:
        m["previous"] = previous
    return compose_layers(m, layers)


def compose_layers(manifest, layers):
    """Put the layer entries into a manifest (replacing any there), keeping the legacy `search` key in step with the `search-us` layer."""
    m = {k: v for k, v in manifest.items() if k not in ("layers", "search")}
    m["layers"] = sorted((dict(l) for l in layers), key=lambda l: l["id"])
    s = next((l for l in m["layers"] if l["id"] == "search-us"), None)
    if s:
        m["search"] = {"version": s["version"], "index": s["base"] + s["main"] if s.get("main") else s.get("index"), "bytes": s.get("bytes")}
    return m


def layer_entry(a, objs, total, extra=None):
    """The `layers[]` entry: id, version, files (the small ones, with sha256 and size) and the total including members of an index."""
    base = "search" if a.layer_id == "search-us" else f"layers/{a.layer_id}"
    e = {"id": a.layer_id, "title": a.title or a.layer_id, "version": a.layer_version, "kind": a.kind, "base": f"{base}/{a.layer_version}/",
         "bytes": total, "required": False, "files": [{"file": o["key"].split(f"/{a.layer_version}/", 1)[1], "bytes": o["bytes"], "sha256": o["sha256"]} for o in objs
                                                      if o.get("listed", True)]}
    if a.min_app:
        e["min_app"] = a.min_app
    if a.credit:
        e["credits"] = a.credit
    if a.depends_on:
        e["depends_on"] = a.depends_on.split(",")
    e.update(extra or {})
    return e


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
            "timed": ["uv", "run", "python", "scripts/ww/timed_roads.py", f"{t}/filt", "--date", iso_date(self.a.date),
                      "--note", f"Geofabrik extracts of {iso_date(self.a.date)}, ODbL", "--out", f"{r}/timed_roads.txt"],
            "scc": ["uv", "run", "python", uc, "scc", "--work", w, "--states", st, "--jobs", self.jobs],
            "cells": ["uv", "run", "--with", "timezonefinder", "python", uc, "cells", "--work", w, "--jobs", self.jobs],
            "index": ["uv", "run", "python", uc, "index", "--work", w],
            "components": ["uv", "run", "--with", "scipy", "python", "scripts/ww/cell_components.py", f"{t}/cells", f"{r}/cell-components.json"],
            "highways": ["uv", "run", "python", "scripts/ww/highway_skeleton.py", f"{t}/cells", f"{r}/us-highways.lbsk.xz"],
            "pack": ["uv", "run", "--with", "pmtiles", "python", "scripts/ww/pack_cells.py", f"{t}/cells", f"{r}/cells"],
        }


# ------------------------------------------------------------------ town table check (NAV-12b)

TOWNS_RE = re.compile(r"(\d+) town only in the engine, (\d+) only in the table")


def towns_problem(returncode, output):
    """None when the town table passes, else why the update must stop. The check (`lowbridge-cells towns`, PR 373) prints
    "roads: A town and B country in both, M town only in the engine, X only in the table". X has to be 0: such a road would be charged
    too much by the long-trip bound, which could lose the best route. M (a town the table lacks) is harmless. A non-zero exit
    (for example "no town squares in this file") or output that cannot be read also stops the update."""
    if returncode:
        return f"the town table check failed (exit {returncode}): {output.strip()[-300:] or 'no output'}"
    m = TOWNS_RE.search(output)
    if not m:
        return f"the town table check printed nothing readable: {output.strip()[-300:] or 'no output'}"
    if int(m.group(2)):
        return f"the town table calls {m.group(2)} roads' squares towns where the engine says country; the skeleton's table is wrong for these cells"
    return None


def cells_tool():
    tool = os.environ.get("LB_CELLS_TOOL")
    if not tool:
        pkg = ROOT / "engine" / "swift" / "LowbridgeEngine"
        subprocess.run(["swift", "build", "-c", "release", "--package-path", str(pkg), "--product", "lowbridge-cells"], check=True)
        tool = str(pkg / ".build" / "release" / "lowbridge-cells")
    return tool


def stage_towns(ctx, env):
    """Whole graph from the cells of this run, the skeleton unpacked, `lowbridge-cells towns`; raises SystemExit when the table fails."""
    whole, raw = ctx.tool / "towns-whole.graph", ctx.tool / "towns-skeleton.lbsk"
    try:
        if subprocess.run(["uv", "run", "python", "scripts/ww/whole_from_cells.py", str(ctx.tool / "cells"), str(whole)], cwd=ROOT, env=env).returncode:
            raise SystemExit("stage towns failed: could not make the whole graph the check needs; fix it and run the same command again")
        raw.write_bytes(lzma.decompress((ctx.release / "us-highways.lbsk.xz").read_bytes()))
        cmd = [cells_tool(), "towns", str(raw), str(whole)] + (["--inside", ctx.a.towns_inside] if getattr(ctx.a, "towns_inside", None) else [])
        r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
        out = r.stdout + r.stderr
        log(out.strip())
        why = towns_problem(r.returncode, out)
        if why:
            raise SystemExit(f"stage towns failed, update stopped: {why}")
    finally:
        whole.unlink(missing_ok=True)
        raw.unlink(missing_ok=True)


# ------------------------------------------------------------------ layers

def read_registry(ctx):
    f = ctx.work / "layers" / "registry.json"
    return json.loads(f.read_text()) if f.exists() else {}


def write_registry(ctx, reg):
    (ctx.work / "layers").mkdir(parents=True, exist_ok=True)
    write_atomic(ctx.work / "layers" / "registry.json", json.dumps(reg, indent=1))


def recompose(ctx):
    """Rewrite the current core release's world.json with the registry's layers. Core objects are not read, hashed or listed; the previous
    manifest is kept as world.history/<n>.json so a layer change is undone by putting that file back."""
    idx = read_index(ctx.rel_root)
    if not idx["current"]:
        return None
    f = ctx.rel_root / idx["current"] / "world.json"
    if not f.exists():
        return None
    hist = f.parent / "world.history"
    hist.mkdir(exist_ok=True)
    shutil.copyfile(f, hist / f"{len(list(hist.iterdir())) + 1:03d}.json")
    m = compose_layers(json.loads(f.read_text()), [e["entry"] for e in read_registry(ctx).values()])
    write_atomic(f, json.dumps(m, separators=(",", ":")))
    return f


def stage_pack_layer(a, src, base, cache):
    """A search pack as `us_search.py pack` writes it (NAV-4): `manifest.json` (written last by the publish script) lists the other files
    with their sizes and sha256, normally `search.pmtiles` and `LICENSES.txt`. `src` is a folder, or the https folder of an already
    published pack (then nothing is read from disk, the objects are taken as in the bucket and only their listed sizes and hashes are used)."""
    remote = src.startswith("http")
    if remote:
        import urllib.request
        req = urllib.request.Request(src.rstrip("/") + "/manifest.json", headers={"User-Agent": "curl/8"})
        raw = urllib.request.urlopen(req, timeout=60).read()
        man = json.loads(raw)
        mobj = {"key": f"{base}manifest.json", "path": None, "bytes": len(raw), "sha256": hashlib.sha256(raw).hexdigest(), "listed": True}
    else:
        d = Path(src)
        man = json.loads((d / "manifest.json").read_text())
        mobj = {"key": f"{base}manifest.json", "path": str(d / "manifest.json"), "bytes": (d / "manifest.json").stat().st_size,
                "sha256": sha256_file(d / "manifest.json", cache), "listed": True}
    objs, bad = [], []
    for f in man["files"]:
        o = {"key": base + f["name"], "path": None if remote else str(Path(src) / f["name"]), "bytes": f["size"], "sha256": f["sha256"], "listed": True}
        if not remote:
            p = Path(o["path"])
            if not p.exists() or p.stat().st_size != f["size"]:
                bad.append(f["name"])
            elif a.hash_layer and sha256_file(p, cache) != f["sha256"]:
                bad.append(f["name"] + " (sha256)")
        objs.append(o)
    if bad:
        raise SystemExit(f"{src}: missing, the wrong size or the wrong hash: {bad}")
    main = man["files"][0]["name"]
    extra = {"main": main, "manifest": "manifest.json", "format": man.get("format"), "min_zoom": man.get("min_zoom"), "max_zoom": man.get("max_zoom"),
             "states": len(man.get("states", {})), "license": man.get("license"), "attribution": man.get("attribution")}
    return objs + [mobj], {k: v for k, v in extra.items() if v is not None}


def cmd_layer_stage(ctx):
    a = ctx.a
    if not (a.layer_id and a.layer_dir and a.layer_version):
        raise SystemExit("layer-stage needs --layer-id, --layer-dir and --layer-version")
    d = Path(a.layer_dir) if not a.layer_dir.startswith("http") else None
    base = f"{'search' if a.layer_id == 'search-us' else 'layers/' + a.layer_id}/{a.layer_version}/"
    cache_file = ctx.work / "hashcache.json"
    cache = json.loads(cache_file.read_text()) if cache_file.exists() else {}
    if d is None or (d / "manifest.json").exists():
        objs, extra = stage_pack_layer(a, a.layer_dir, base, cache)
    else:
        files = sorted(p for p in d.rglob("*") if p.is_file() and not p.name.startswith("."))
        if not files:
            raise SystemExit(f"{d} has no files")
        objs = [{"key": base + p.relative_to(d).as_posix(), "path": str(p), "bytes": p.stat().st_size, "sha256": sha256_file(p, cache), "listed": True} for p in files]
        extra = {}
    total = sum(o["bytes"] for o in objs)
    reg = read_registry(ctx)
    remote = {}
    old = reg.get(a.layer_id)
    if old and old["version"] != a.layer_version:
        log(f"{a.layer_id}: replaces {old['version']}; the old files stay in the bucket until the owner prunes them")
    if old and old["version"] == a.layer_version:
        remote.update({o["key"]: (o["bytes"], o["sha256"]) for o in json.loads(Path(old["objects"]).read_text())["objects"] if o.get("uploaded")})
    for line in (Path(a.remote_listing).read_text().splitlines() if a.remote_listing else []):
        k, b, h = line.split("\t")
        remote[k] = (int(b), h)
    if a.in_bucket or d is None:
        remote.update({o["key"]: (o["bytes"], o["sha256"]) for o in objs})
    plan, new_bytes = plan_upload(objs, remote)
    ledger = ctx.work / "bucket.json"
    now = a.bucket_bytes if a.bucket_bytes is not None else (json.loads(ledger.read_text())["bytes"] if ledger.exists() else 0)
    ok, text = size_guard(now, new_bytes, a.max_bucket_gb)
    log(f"{a.layer_id} {a.layer_version}: {total / 1e9:.3f} GB, {len(objs)} objects, {new_bytes / 1e9:.3f} GB to upload. {text}")
    if not ok:
        raise SystemExit("over the bucket limit: layer not staged")
    out = ctx.work / "layers" / a.layer_id / a.layer_version
    out.mkdir(parents=True, exist_ok=True)
    entry = layer_entry(a, objs, total, extra)
    write_atomic(out / "objects.json", json.dumps({"layer": a.layer_id, "version": a.layer_version, "objects": plan, "new_bytes": new_bytes}, indent=1))
    lines = [f"# Upload plan for layer {a.layer_id} {a.layer_version}. Core files are not touched. Upload the objects, then world.json (from the current release) last."]
    lines += [f"{o['action']:7s} {o['key']}  {o['bytes']}  {o['sha256'][:12]}" for o in plan if o["action"] == "upload" or o.get("listed")]
    lines += [f"({sum(1 for o in plan if not o.get('listed'))} member files not listed)", "upload world.json  (Cache-Control: public, max-age=300)"]
    write_atomic(out / "upload-plan.txt", "\n".join(lines) + "\n")
    reg[a.layer_id] = {"version": a.layer_version, "entry": entry, "objects": str(out / "objects.json")}
    write_registry(ctx, reg)
    write_atomic(ledger, json.dumps({"bytes": now + new_bytes}))
    cache_file.write_text(json.dumps(cache))
    w = recompose(ctx)
    log(f"layer staged: {out}" + (f"; {w} now lists it (core files untouched)" if w else "; no core release yet, the next core run will list it"))


def cmd_layer_remove(ctx):
    reg = read_registry(ctx)
    old = reg.pop(ctx.a.layer_id, None)
    if not old:
        raise SystemExit(f"no layer {ctx.a.layer_id} is staged")
    write_registry(ctx, reg)
    recompose(ctx)
    objs = json.loads(Path(old["objects"]).read_text())["objects"]
    print(f"{ctx.a.layer_id} is out of world.json. Its {len(objs)} objects under {old['entry']['base']} ({sum(o['bytes'] for o in objs) / 1e9:.3f} GB) are no longer needed; "
          f"the owner may delete that prefix after the new world.json is live. Nothing was deleted here, and no core file was touched.")


def cmd_layers(ctx):
    for i, e in sorted(read_registry(ctx).items()):
        l = e["entry"]
        print(f"  {i:20s} {e['version']:18s} {l['bytes'] / 1e6:10.1f} MB  min_app {l.get('min_app', '-')}  credits {len(l.get('credits', []))}")


def verify_layer(ctx, cache=None):
    cache = {} if cache is None else cache
    e = read_registry(ctx).get(ctx.a.layer_id)
    if not e:
        return [f"no layer {ctx.a.layer_id} staged"]
    probs = []
    for o in json.loads(Path(e["objects"]).read_text())["objects"]:
        if o["path"] is None:
            continue  # taken from the bucket's own manifest
        p = Path(o["path"])
        if not p.exists():
            probs.append(f"{o['key']}: missing")
        elif p.stat().st_size != o["bytes"] or sha256_file(p, cache) != o["sha256"]:
            probs.append(f"{o['key']}: size or sha256 differs")
    idx = read_index(ctx.rel_root)
    f = ctx.rel_root / (idx["current"] or "none") / "world.json"
    if f.exists() and not any(l["id"] == ctx.a.layer_id and l["version"] == e["version"] for l in json.loads(f.read_text()).get("layers", [])):
        probs.append("the current world.json does not list this layer version")
    return probs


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
    places = None
    if ctx.a.places_file:
        pf = Path(ctx.a.places_file)
        places = {"file": f"places/{ctx.version}/{pf.name}", "bytes": pf.stat().st_size, "sha256": sha256_file(pf, cache)}
        objs.append({"key": places["file"], "path": str(pf), "bytes": places["bytes"], "sha256": places["sha256"]})
    idxfile = read_index(ctx.rel_root)
    base = idxfile["current"] if idxfile["current"] != ctx.version else idxfile["previous"]  # a rerun of this version compares with the one before it
    prev = next((r for r in idxfile["releases"] if r["version"] == base), None)
    remote = {}
    if prev:
        remote = {o["key"]: (o["bytes"], o["sha256"]) for o in json.loads((ctx.rel_root / prev["version"] / "objects.json").read_text())["objects"]}
    for line in (Path(ctx.a.remote_listing).read_text().splitlines() if ctx.a.remote_listing else []):
        k, b, h = line.split("\t")
        remote[k] = (int(b), h)
    for o in objs:  # the basemap is live (it is what the app reads today)
        if o["key"] not in remote and o["path"] is None:
            remote[o["key"]] = (o["bytes"], o["sha256"])
    objs, new_bytes = plan_upload(objs, remote)
    core_bytes = sum(o["bytes"] for o in objs) + 100_000  # + world.json
    log(f"core: {core_bytes / 1e9:.3f} GB (basemap + cells + place list); free tier {R2_FREE_GB:g} GB, target {ctx.a.core_target_gb:g} GB")
    if core_bytes > ctx.a.core_max_gb * 1e9:
        raise SystemExit(f"the core alone is over {ctx.a.core_max_gb:g} GB: trim it (docs/data-refresh.md, 'Trimming the core') or pass --core-max-gb")
    if core_bytes > ctx.a.core_target_gb * 1e9:
        log(f"WARNING: the core is over the {ctx.a.core_target_gb:g} GB target by {(core_bytes - ctx.a.core_target_gb * 1e9) / 1e9:.2f} GB")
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
    manifest = build_manifest(ctx.version, planet, basemaps, cells_entry, previous, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                              core_bytes, places, [e["entry"] for e in read_registry(ctx).values()])
    ctx.release.mkdir(parents=True, exist_ok=True)
    write_atomic(ctx.release / "objects.json", json.dumps({"version": ctx.version, "objects": objs, "new_bytes": new_bytes, "bucket_bytes_before": bucket_now,
                                                           "bucket_bytes_after": bucket_now + new_bytes}, indent=1))
    plan = [f"# Upload plan for {ctx.version}. The pipeline never uploads: the owner approves, then uploads in this order, world.json last."]
    plan += [f"{o['action']:7s} {o['key']}  {o['bytes']}  {o['sha256'][:12]}" for o in objs]
    plan += ["upload world.json  (Cache-Control: public, max-age=300)"]
    write_atomic(ctx.release / "upload-plan.txt", "\n".join(plan) + "\n")
    write_atomic(ctx.release / "world.json", json.dumps(manifest, separators=(",", ":")))  # LAST
    return {"cells_bytes": cells_bytes, "core_bytes": core_bytes, "new_bytes": new_bytes, "bucket_bytes_after": bucket_now + new_bytes}


def cmd_plan_or_run(ctx):
    ctx.check_fingerprint()
    cmds = ctx.commands()
    log(f"release {ctx.version}: {len(ctx.states)} states, OSM date {ctx.a.date}, work {ctx.work}")
    for s in STAGES:
        state = "done" if ctx.done(s) else "todo"
        shown = " ".join(cmds[s]) if s in cmds else {"basemap": f"reference build {ctx.a.basemap_build}",
                                                    "manifest": "hash objects, size guard, write world.json last",
                                                    "towns": "whole graph from the cells, then lowbridge-cells towns; stops the update on any road the table calls a town wrongly"}[s]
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
        elif s == "towns":
            stage_towns(ctx, env)
        elif s == "manifest":
            stats = stage_manifest(ctx, cache)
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
    if ctx.a.layer_id:
        probs = verify_layer(ctx)
        if probs:
            raise SystemExit("verify failed:\n  " + "\n  ".join(probs))
        print(f"layer {ctx.a.layer_id}: all objects match")
        return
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
    p.add_argument("cmd", choices=["plan", "run", "verify", "status", "rollback", "prune", "layer-stage", "layer-remove", "layers"])
    p.add_argument("--work", required=True)
    p.add_argument("--date", default="261215", help="Geofabrik extract date, yymmdd")
    p.add_argument("--states", help="comma list, or all (default all)")
    p.add_argument("--territories", action="store_true", help="add Puerto Rico and the US Virgin Islands")
    p.add_argument("--jobs", type=int, default=2)
    p.add_argument("--tool-dir", help="adopt an existing us_cells.py work folder instead of <work>/tool")
    p.add_argument("--skip", default="", help="comma list of stages to treat as done (with --tool-dir, for data built before this script)")
    p.add_argument("--version")
    p.add_argument("--layer-id")
    p.add_argument("--layer-dir")
    p.add_argument("--layer-version")
    p.add_argument("--kind", default="search")
    p.add_argument("--title")
    p.add_argument("--credit", action="append", help="a credit line the About screen owes while the layer is on (repeatable)")
    p.add_argument("--min-app")
    p.add_argument("--depends-on")
    p.add_argument("--hash-layer", action="store_true", help="hash every file of a pack against its manifest.json (reads the files)")
    p.add_argument("--in-bucket", action="store_true", help="the layer's objects are already uploaded (do not plan them)")
    p.add_argument("--places-file", help="the core place list (states, cities, ZIPs), uploaded with the core")
    p.add_argument("--core-max-gb", type=float, default=10.0, help="the free tier: the core alone must fit")
    p.add_argument("--core-target-gb", type=float, default=9.0)
    p.add_argument("--basemap-build", default="20261215")
    p.add_argument("--basemap-manifest")
    p.add_argument("--bucket-bytes", type=int, help="what the bucket holds now (default: from the previous release)")
    p.add_argument("--max-bucket-gb", type=float, default=30.0)
    p.add_argument("--remote-listing", help="file of key<TAB>bytes<TAB>sha256 lines for what the bucket holds")
    p.add_argument("--max-drift", type=float, default=0.5)
    p.add_argument("--accept-drift", action="store_true")
    p.add_argument("--towns-inside", help="lon0,lat0,lon1,lat1: check only roads inside this box (a run of a few states, away from its cut)")
    p.add_argument("--min-free-gb", type=float, default=25.0)
    a = p.parse_args()
    ctx = Ctx(a)
    {"plan": cmd_plan_or_run, "run": cmd_plan_or_run, "verify": cmd_verify, "status": cmd_status, "rollback": cmd_rollback, "prune": cmd_prune,
     "layer-stage": cmd_layer_stage, "layer-remove": cmd_layer_remove, "layers": cmd_layers}[a.cmd](ctx)


if __name__ == "__main__":
    main()
