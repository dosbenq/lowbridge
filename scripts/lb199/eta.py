"""LB-199: our live-traffic ETA against TomTom's live ETA on 20 Durham/Raleigh trips, one time of day per run.

    uv run python scripts/lb199/eta.py --label evening      # one run, about 20 routing calls plus the flow tiles
    uv run python scripts/lb199/eta.py --label morning      # the second time of day (weekday 7:30 to 9:00 local)
    uv run python scripts/lb199/eta.py --dry                # no network: corridor tiles and typical routes only

Per trip, the same path as the app: route at typical speeds (engine, intersection costs on), flow tiles (zoom 12) within 1 km
of its first 40 min, decoded and matched to edges by the engine's own matcher (`Engine.trafficOverlay`, through the
`lowbridge-traffic` CLI), route again with the overlay; then TomTom Routing with traffic=true, departing now, back to back.

TomTom terms (clause 11.4 as read by the owner): results are kept in memory only. Tiles are cached in this process for no
longer than their Cache-Control max-age (one client, no shared cache) and handed to the engine over a pipe; nothing TomTom
returns, and nothing computed per trip from it, is written. The run writes aggregates only (data/lb199/run-<label>.json) and
a call counter (counts only, data/lb199/calls.json).

Key: read from ~/.config/lowbridge/tomtom.key inside this process. Flow tiles send it in the TomTom-Api-Key header; the
classic Routing API only takes it as a query parameter (LB-196), so that URL is never printed, logged or put in an error.
"""
import argparse
import base64
import datetime as dt
import gzip
import json
import re
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/rq"))
import tomtom as tt  # noqa: E402  (LB-196 Routing client: memory only, counts every attempt)

OUT = ROOT / "data/lb199"
CALLS = OUT / "calls.json"
GRAPH = ROOT / "data/m5/north-carolina.graph"
PKG = ROOT / "engine/swift/LowbridgeEngine"
TILE_URL = "https://api.tomtom.com/maps/orbis/traffic/flow/vector/tile/{z}/{x}/{y}?apiVersion=2&attributes=" \
           "tags(road_category,road_subcategory,relative_speed,absolute_speed,openlr,part_of_two_way_road,road_closure)"
HORIZON_S = 2400        # first 40 min of the route (the app uses the same)
STORY_BUDGET = 600      # TomTom calls for the whole story, both runs and the smoke tests
BOX = (35.6, 36.15, -79.05, -78.5)  # Durham, Chapel Hill, Raleigh, Cary


def pick_trips(n_city=8, n_sub=9, n_hwy=3):
    """20 car trips from the committed LB-192 set (tests/rq/trips500.json) with both ends in the Durham/Raleigh box, by id."""
    trips = json.load(open(ROOT / "tests/rq/trips500.json"))["trips"]
    s, n, w, e = BOX
    inside = [t for t in trips if t["mode"] == "car" and all(s < t[k]["lat"] < n and w < t[k]["lon"] < e for k in ("origin", "destination"))]
    inside.sort(key=lambda t: t["id"])
    want = {"city": n_city, "suburban": n_sub, "highway": n_hwy}
    out = []
    for t in inside:
        if want.get(t["stratum"], 0) > 0:
            want[t["stratum"]] -= 1
            out.append(t)
    return out


# ---- calls -------------------------------------------------------------------------------------------------------------

def load_calls():
    return json.loads(CALLS.read_text()) if CALLS.exists() else {"tiles": 0, "routing": 0, "runs": []}


def save_calls(c):
    OUT.mkdir(parents=True, exist_ok=True)
    CALLS.write_text(json.dumps(c, indent=1))


class Budget:
    """Stops before the story's total would pass STORY_BUDGET or this run's cap."""

    def __init__(self, calls, cap):
        self.calls, self.cap, self.used = calls, cap, 0

    def take(self, kind):
        total = self.calls["tiles"] + self.calls["routing"]
        if self.used >= self.cap or total >= STORY_BUDGET:
            raise tt.BudgetExhausted("call budget reached")
        self.add(kind, 1)

    def add(self, kind, n):
        """Record calls already made (retries the Routing client made on its own)."""
        if n > 0:
            self.used += n
            self.calls[kind] += n
            save_calls(self.calls)


# ---- flow tiles: in-memory client cache honouring Cache-Control ------------------------------------------------------------

def max_age(cache_control):
    """Seconds a response may be cached, or 0 (no-store, no-cache, private-only is fine for one client, no header: 0)."""
    if not cache_control:
        return 0
    cc = cache_control.lower()
    if "no-store" in cc or "no-cache" in cc:
        return 0
    m = re.search(r"max-age\s*=\s*(\d+)", cc)
    return int(m.group(1)) if m else 0


class TileCache:
    """Per-process memory cache: tile -> (bytes, fetched_at, expires_at). Expired entries are dropped, never served."""

    def __init__(self, fetch, clock=time.time):
        self.fetch, self.clock, self.mem, self.hits, self.misses = fetch, clock, {}, 0, 0

    def get(self, tile):
        now = self.clock()
        for k in [k for k, v in self.mem.items() if v[2] <= now]:
            del self.mem[k]
        if tile in self.mem:
            self.hits += 1
            return self.mem[tile][0], self.mem[tile][1]
        self.misses += 1
        body, cc = self.fetch(tile)
        age = max_age(cc)
        if age > 0:
            self.mem[tile] = (body, now, now + age)
        return body, now


def tile_fetcher(key, budget, opener=urllib.request.urlopen):
    def fetch(tile):
        z, x, y = tile
        budget.take("tiles")
        req = urllib.request.Request(TILE_URL.format(z=z, x=x, y=y), headers={
            "TomTom-Api-Key": key, "Accept": "application/vnd.mapbox-vector-tile", "Accept-Encoding": "gzip"})
        try:
            with opener(req, timeout=30) as r:
                body = r.read()
                if r.headers.get("Content-Encoding") == "gzip" or body[:2] == b"\x1f\x8b":
                    body = gzip.decompress(body)
                return body, r.headers.get("Cache-Control")
        except urllib.error.HTTPError as e:  # status only: the request (and its header) never reaches a message
            raise RuntimeError(f"flow tile HTTP {e.code}") from None
        except Exception as e:
            raise RuntimeError(f"flow tile {type(e).__name__}") from None
    return fetch


# ---- engine ------------------------------------------------------------------------------------------------------------

class EngineProc:
    def __init__(self, graph=GRAPH):
        exe = PKG / ".build/release/lowbridge-traffic"
        subprocess.run(["swift", "build", "-c", "release", "--product", "lowbridge-traffic"], cwd=PKG, check=True,
                       stdout=subprocess.DEVNULL)
        self.p = subprocess.Popen([str(exe), "serve", str(graph)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(self, cmd):
        self.p.stdin.write(json.dumps(cmd) + "\n")
        self.p.stdin.flush()
        return json.loads(self.p.stdout.readline())

    def close(self):
        self.p.stdin.close()
        self.p.wait(timeout=30)


def request(t):
    return {"origin": {"lat": t["origin"]["lat"], "lon": t["origin"]["lon"]},
            "destination": {"lat": t["destination"]["lat"], "lon": t["destination"]["lon"]},
            "options": {"intersection_costs": True}}  # explicit, so LB-198 (default on) changes nothing here


# ---- aggregates ----------------------------------------------------------------------------------------------------------

def pct(xs, p):
    s = sorted(xs)
    return s[min(len(s) - 1, int(round(p * (len(s) - 1))))] if s else None


def aggregate(rows):
    """rows: per-trip dicts in memory (ours_typical_s, ours_live_s, tt_live_s, tt_free_s, ...). Returns aggregates only."""
    def err(a, b):
        return [(r[a] - r[b]) / r[b] for r in rows if r.get(a) and r.get(b)]

    def summ(xs):
        if not xs:
            return None
        ab = [abs(x) for x in xs]
        return {"n": len(xs), "median_abs_pct": round(100 * statistics.median(ab), 1), "p90_abs_pct": round(100 * pct(ab, 0.9), 1),
                "mean_signed_pct": round(100 * statistics.mean(xs), 1), "within_10pct": sum(a <= 0.10 for a in ab)}
    def med(xs, nd=1):
        xs = [x for x in xs if x is not None]
        return round(statistics.median(xs), nd) if xs else None
    ok = [r for r in rows if r.get("tt_live_s") and r.get("ours_live_s")]
    ours_d = [r["ours_live_s"] - r["ours_typical_s"] for r in ok]
    tt_d = [r["tt_live_s"] - r["tt_free_s"] for r in ok if r.get("tt_free_s")]
    corr = None
    if len(ours_d) == len(tt_d) and len(ok) >= 3 and statistics.pstdev(ours_d) > 0 and statistics.pstdev(tt_d) > 0:
        corr = round(statistics.correlation(ours_d, tt_d), 2)
    return {
        "trips": len(rows), "compared": len(ok),
        "live_vs_tomtom_live": summ(err("ours_live_s", "tt_live_s")),
        "typical_vs_tomtom_live": summ(err("ours_typical_s", "tt_live_s")),
        "typical_vs_tomtom_traffic_off": summ(err("ours_typical_s", "tt_free_s")),
        "delay_s": {"ours_median": round(statistics.median(ours_d), 1) if ours_d else None,
                    "tomtom_median": round(statistics.median(tt_d), 1) if tt_d else None,
                    "ours_total": round(sum(ours_d)), "tomtom_total": round(sum(tt_d)), "correlation": corr},
        "route_changed_by_traffic": sum(r.get("changed", False) for r in rows),
        "match_rate_median": med([r.get("match_rate") for r in rows], 4),
        "match_rate_min": min([r["match_rate"] for r in rows if r.get("match_rate") is not None], default=None),
        "tiles_per_trip_median": med([r.get("tiles") for r in rows]),
        "tiles_per_trip_max": max([r["tiles"] for r in rows], default=None),
        "covered_share_median": med([r.get("covered") for r in rows], 3),
        "overlay_ms_median": med([r.get("overlay_ms") for r in rows]),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", default=dt.datetime.now().strftime("%H%M"))
    ap.add_argument("--cap", type=int, default=250, help="TomTom calls this run may use")
    ap.add_argument("--trips", type=int, default=20)
    ap.add_argument("--dry", action="store_true")
    a = ap.parse_args()
    trips = pick_trips()[:a.trips]
    calls = load_calls()
    budget = Budget(calls, a.cap)
    eng = EngineProc()
    key = None if a.dry else tt.read_key()
    cache = TileCache(tile_fetcher(key, budget)) if key else None
    client = tt.TomTomClient(key, max_calls=a.cap) if key else None
    rows, failures = [], 0
    started = dt.datetime.now().astimezone()
    try:
        for t in trips:
            c = eng.ask({"cmd": "corridor", "request": request(t), "horizon_s": HORIZON_S})
            typ = (c.get("response") or {}).get("route")
            if not typ:
                failures += 1
                continue
            row = {"ours_typical_s": typ["duration_s"], "tiles": len(c["tiles"])}
            if a.dry:
                rows.append(row)
                continue
            try:
                got = [(z, x, y, *cache.get((z, x, y))) for z, x, y in c["tiles"]]
                age = max(0.0, time.time() - min(g[4] for g in got)) if got else 0.0
                r = eng.ask({"cmd": "route", "request": request(t), "age_s": round(age, 1),
                             "tiles": [{"z": z, "x": x, "y": y, "mvt_b64": base64.b64encode(b).decode()} for z, x, y, b, _ in got]})
                live = r["response"]["route"]
                budget.take("routing")
                before = client.calls
                try:
                    ref = client.route((t["origin"]["lat"], t["origin"]["lon"]), (t["destination"]["lat"], t["destination"]["lon"]), traffic=True)
                finally:
                    budget.add("routing", client.calls - before - 1)  # retries beyond the one already counted
            except (tt.TomTomError, RuntimeError) as e:
                print("trip failed:", e, flush=True)
                failures += 1
                continue
            print("overlay timing", {k: r.get("stats", {}).get(k) for k in ("decode_ms", "index_ms", "match_ms", "edge_samples", "pieces")}, flush=True)
            row.update({"ours_live_s": live["duration_s"], "match_rate": r.get("match_rate"), "overlay_ms": r.get("overlay_ms"),
                        "covered": (live.get("traffic") or {}).get("covered_m", 0) / max(live["distance_m"], 1),
                        "changed": live.get("edge_ids") != typ.get("edge_ids")})
            if ref:
                row.update({"tt_live_s": ref["time_s"], "tt_free_s": ref["no_traffic_s"]})
            rows.append(row)
            print(f"trip {len(rows)}/{len(trips)} done", flush=True)  # no times: those are per-trip TomTom-derived numbers
    except tt.BudgetExhausted:
        print("call budget reached; aggregating what ran", flush=True)
    finally:
        eng.close()
    agg = aggregate(rows)
    agg.update({"label": a.label, "started_local": started.strftime("%a %Y-%m-%d %H:%M %Z"), "failures": failures,
                "calls_this_run": budget.used, "tile_cache": {"hits": cache.hits, "misses": cache.misses} if cache else None,
                "horizon_s": HORIZON_S, "zoom": 12})
    if not a.dry:
        calls["runs"].append({"label": a.label, "calls": budget.used})
        save_calls(calls)
        OUT.mkdir(parents=True, exist_ok=True)
        (OUT / f"run-{a.label}.json").write_text(json.dumps(agg, indent=1))
    print(json.dumps(agg, indent=1))
    print("TomTom calls: this run", budget.used, "story total", calls["tiles"] + calls["routing"], "of", STORY_BUDGET)


if __name__ == "__main__":
    main()
