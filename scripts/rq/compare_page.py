"""LB-194: local A-to-B route comparison page. One command, http://127.0.0.1:<port>, bound to 127.0.0.1 only.

  uv run scripts/rq/compare_page.py            # Lowbridge, OSRM, Valhalla
  uv run scripts/rq/compare_page.py --tomtom   # also allow TomTom traffic-off and live-traffic routes (off by default)

It re-runs itself with the LB-192 venv (data/lb192/venv, see scripts/rq/routers.sh setup|build) because Valhalla, shapely and
pyproj live there. The map reads the local PMTiles file (data/lb013/nc-z14.pmtiles) through this server, so there is no tile
service. Typed places come from the search index (data/m8/north-carolina.search.sqlite). OSRM is started with
`routers.sh start` if it is not already up. Google Maps and Apple Maps buttons are plain links; nothing is fetched from them.

TomTom (LB-196): off unless --tomtom is given. When on, each press of "Fetch TomTom" makes two Routing API calls
(traffic=false, traffic=true). Under TomTom's terms (clause 11.4, as read 2026-12-15) responses are held in memory for the
current page view only: never written to disk, logged, or cached beyond Cache-Control, and every response this server sends is
no-store. Only the call count is kept (shown on the page). TomTom-derived routes and times are labelled "© TomTom" on the map
and in the table. The key is read from ~/.config/lowbridge/tomtom.key inside this process, sent as the `key` query parameter
(the TomTom-Api-Key header was rejected), and never sent to the browser or printed.
"""
import argparse
import csv
import json
import os
import re
import signal
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
STATIC = HERE / "compare_page_static"
VENV_PY = ROOT / "data/lb192/venv/bin/python"
KEY_FILE = Path.home() / ".config/lowbridge/tomtom.key"
TOMTOM_URL = "https://api.tomtom.com/routing/1/calculateRoute/{o}:{d}/json"
FLAG_PCT = 15.0
OUTLIER_TABLE_ROW = re.compile(r"^\|\s*([ct]\d{3})\s*\|\s*(route|time|mixed)\s*\|")


# ---- pure helpers (unit-tested) ---------------------------------------------------------------------------------------------

def google_maps_url(o, d):
    return ("https://www.google.com/maps/dir/?api=1&origin=%.6f,%.6f&destination=%.6f,%.6f&travelmode=driving"
            % (o[0], o[1], d[0], d[1]))


def apple_maps_url(o, d):
    return "https://maps.apple.com/?saddr=%.6f,%.6f&daddr=%.6f,%.6f&dirflg=d" % (o[0], o[1], d[0], d[1])


def time_flag(our_s, live_s, pct=FLAG_PCT):
    """Our time against TomTom live. -> {"off_pct", "flag"}; flag is True when |ours / live - 1| > pct percent."""
    if not our_s or not live_s:
        return None
    off = (our_s / live_s - 1) * 100
    return {"off_pct": round(off, 1), "flag": abs(off) > pct}


def parse_tomtom(j):
    """TomTom Routing API calculateRoute JSON -> {"time_s", "km", "line": [(lon, lat)]} or None."""
    try:
        r = j["routes"][0]
        s = r["summary"]
        line = [(p["longitude"], p["latitude"]) for leg in r["legs"] for p in leg["points"]]
        return {"time_s": float(s["travelTimeInSeconds"]), "km": s["lengthInMeters"] / 1000, "line": line,
                "free_flow_s": s.get("noTrafficTravelTimeInSeconds")}
    except (KeyError, IndexError, TypeError):
        return None


def fts_query(text):
    """User text -> FTS5 MATCH string: every word a quoted prefix term. None when nothing searchable."""
    words = re.findall(r"[\w]+", text.lower())
    return " ".join('"%s"*' % w for w in words) if words else None


def search_places(db_path, text, limit=8):
    q = fts_query(text)
    if not q:
        return []
    con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        rows = con.execute(
            "SELECT p.name, p.context, p.detail, p.lat_e7, p.lon_e7 FROM place_fts f JOIN place p ON p.id = f.rowid "
            "WHERE place_fts MATCH ? ORDER BY p.rank DESC, bm25(place_fts) LIMIT ?", (q, limit)).fetchall()
    except sqlite3.OperationalError:
        return []
    finally:
        con.close()
    return [{"name": n, "context": c, "detail": d, "lat": la / 1e7, "lon": lo / 1e7} for n, c, d, la, lo in rows]


def load_outliers(report_md, report_csv):
    """Outlier trips of the LB-192 report: ids and kind from the markdown table, exact coordinates from the CSV."""
    coords = {r["id"]: r for r in csv.DictReader(open(report_csv))}
    out, seen = [], set()
    for line in open(report_md):
        m = OUTLIER_TABLE_ROW.match(line)
        if not m or m.group(1) in seen or m.group(1) not in coords:
            continue
        seen.add(m.group(1))
        c = coords[m.group(1)]
        cells = [x.strip() for x in line.strip().strip("|").split("|")]
        out.append({"id": m.group(1), "kind": m.group(2), "stratum": c["stratum"], "mode": c["mode"],
                    "o": [float(c["s_lat"]), float(c["s_lon"])], "d": [float(c["t_lat"]), float(c["t_lon"])],
                    "lb_s": float(c["lb_time_s"]), "note": cells[-1] if len(cells) > 7 else ""})
    return out


def range_of(header, size):
    """HTTP Range header -> (start, end) inclusive, or None for no/invalid header."""
    m = re.fullmatch(r"bytes=(\d*)-(\d*)", header or "")
    if not m or (not m.group(1) and not m.group(2)):
        return None
    if not m.group(1):
        n = int(m.group(2))
        return max(0, size - n), size - 1
    start = int(m.group(1))
    end = int(m.group(2)) if m.group(2) else size - 1
    return (start, min(end, size - 1)) if start < size else None


# ---- providers -------------------------------------------------------------------------------------------------------------

class TomTom:
    """Memory-only TomTom Routing client. Counts calls; stores nothing."""

    def __init__(self):
        self.calls = 0
        self.header_ok = False  # the classic Routing API rejected the TomTom-Api-Key header (HTTP 401/403) when tried on 2026-12-15, so use the documented `key` query parameter; set True to try the header first
        self.lock = threading.Lock()

    def _call(self, o, d, traffic, depart_at=None):
        key = KEY_FILE.read_text().strip()  # read per call, inside this process, never forwarded anywhere but TomTom
        params = {"traffic": "true" if traffic else "false", "travelMode": "car", "routeType": "fastest",
                  "routeRepresentation": "polyline"}
        if depart_at:
            params["departAt"] = depart_at
        base = TOMTOM_URL.format(o="%.6f,%.6f" % tuple(o), d="%.6f,%.6f" % tuple(d)) + "?" + urllib.parse.urlencode(params)
        for use_header in ((True, False) if self.header_ok else (False,)):
            url, headers = base, {"Accept": "application/json"}
            if use_header:
                headers["TomTom-Api-Key"] = key
            else:
                url += "&key=" + urllib.parse.quote(key)
            with self.lock:
                self.calls += 1
            try:
                with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=30) as r:
                    return parse_tomtom(json.load(r)), None
            except urllib.error.HTTPError as e:  # never put the request or URL into a message
                if use_header and e.code in (401, 403):
                    self.header_ok = False
                    continue
                try:  # TomTom's error body names the bad parameter; it never echoes the request or the key
                    msg = json.load(e).get("detailedError", {}).get("message", "")[:120]
                except Exception:
                    msg = ""
                return None, f"TomTom HTTP {e.code} {msg}".strip()
            except Exception as e:
                return None, f"TomTom {type(e).__name__}"
        return None, "TomTom HTTP 401/403 (header and key parameter)"

    def route_pair(self, o, d, depart_iso):
        """-> {"tomtom_off": (result, err), "tomtom_live": (result, err)}. Two API calls."""
        dep = None
        try:
            t = datetime.fromisoformat(depart_iso) if depart_iso else None
            if t and t.astimezone(timezone.utc) > datetime.now(timezone.utc) + timedelta(minutes=10):
                dep = t.astimezone().isoformat(timespec="seconds")
        except ValueError:
            pass
        return {"tomtom_off": self._call(o, d, False, dep), "tomtom_live": self._call(o, d, True, dep)}


class Providers:
    def __init__(self, a):
        import compare  # scripts/rq/compare.py (needs shapely, pyproj: the LB-192 venv)
        self.compare = compare
        self.a = a
        self.trips_truck = compare.load_trips(ROOT / "tests/rq/trips500.json")[1]
        self.valhalla = compare.valhalla_provider(a.valhalla_config, self.trips_truck)
        self.osrm = compare.osrm_provider(a.osrm_url)
        self.val_lock = threading.Lock()  # one Valhalla Actor, not assumed thread safe
        self.tomtom = TomTom() if a.tomtom else None
        self.eng, self.eng_lock = None, threading.Lock()
        self._engine_ask('{"origin":{"lat":35.78,"lon":-78.64},"destination":{"lat":35.79,"lon":-78.65}}')  # warm up: load graph and snap index now

    def _engine_ask(self, line):
        """One request line to the long-running `lowbridge-route serve` process (started on first use, restarted if it died)."""
        with self.eng_lock:
            for attempt in (0, 1):
                if self.eng is None or self.eng.poll() is not None:
                    self.eng = subprocess.Popen([self.a.engine, "serve", self.a.graph], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                                stderr=subprocess.DEVNULL)
                try:
                    self.eng.stdin.write((line + "\n").encode())
                    self.eng.stdin.flush()
                    out = self.eng.stdout.readline()
                    if out:
                        return json.loads(out)
                except (BrokenPipeError, ValueError):
                    pass
                self.eng.kill()
                self.eng = None
            raise RuntimeError("engine died")

    def close(self):
        if self.eng and self.eng.poll() is None:
            self.eng.stdin.close()
            self.eng.wait(timeout=5)

    def lowbridge(self, t, depart_iso):
        r = {"origin": t["origin"], "destination": t["destination"], "options": {"cost_model": "base"}}
        if depart_iso:
            r["departure_time"] = depart_iso
        if t["mode"] == "truck":
            r["vehicle"] = self.trips_truck
        try:
            d = self._engine_ask(json.dumps(r))
        except Exception as e:
            return None, f"engine: {type(e).__name__}"
        if d.get("status") != "ok":
            return None, (d.get("error") or {}).get("message", "no route")
        rt = d["route"]
        return {"time_s": rt["duration_s"], "km": rt["distance_m"] / 1000,
                "line": [tuple(c) for c in rt["geometry"]["coordinates"]],
                "warnings": sorted({w["code"] for w in rt.get("warnings", [])})}, None

    def route_all(self, o, d, mode, depart_iso, want_tomtom):
        t = {"origin": {"lat": o[0], "lon": o[1]}, "destination": {"lat": d[0], "lon": d[1]}, "mode": mode}
        res = {"lowbridge": self.lowbridge(t, depart_iso)}
        res["osrm"] = (self.osrm(t), None)
        with self.val_lock:
            res["valhalla"] = (self.valhalla(t), None)
        for name in ("osrm", "valhalla"):
            if res[name][0] is None:
                res[name] = (None, "no route or router down")
        if want_tomtom and self.tomtom:
            res.update(self.tomtom.route_pair(o, d, depart_iso))
        out = {}
        mine = res["lowbridge"][0]
        for name, (r, err) in res.items():
            if r is None:
                out[name] = {"error": err}
                continue
            ov = 1.0 if name == "lowbridge" else (round(self.compare.overlap(mine["line"], r["line"]), 4) if mine else None)
            out[name] = {"time_s": round(r["time_s"], 1), "km": round(r["km"], 3), "overlap": ov,
                         "line": [[round(x, 5), round(y, 5)] for x, y in r["line"]], "warnings": r.get("warnings", [])}
        if mine and "time_s" in out.get("tomtom_live", {}):
            out["flag"] = time_flag(mine["time_s"], out["tomtom_live"]["time_s"])
        out["links"] = {"google": google_maps_url(o, d), "apple": apple_maps_url(o, d)}
        return out


# ---- HTTP ------------------------------------------------------------------------------------------------------------------

def make_handler(app):
    class H(BaseHTTPRequestHandler):
        server_version = "lb194"

        def log_message(self, fmt, *args):  # request lines can carry coordinates; keep the log to the status only
            sys.stderr.write("%s %s\n" % (self.command, urllib.parse.urlsplit(self.path).path))

        def _send(self, code, body, ctype="application/json", extra=None):
            if isinstance(body, (dict, list)):
                body = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def do_HEAD(self):
            self.do_GET()

        def do_GET(self):
            u = urllib.parse.urlsplit(self.path)
            q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
            try:
                if u.path == "/":
                    return self._send(200, (STATIC / "index.html").read_bytes(), "text/html; charset=utf-8")
                if u.path.startswith("/static/"):
                    f = (STATIC / u.path[len("/static/"):]).resolve()
                    if f.parent != STATIC.resolve() or not f.is_file():
                        return self._send(404, {"error": "not found"})
                    ct = {".js": "text/javascript", ".css": "text/css", ".txt": "text/plain"}.get(f.suffix, "application/octet-stream")
                    return self._send(200, f.read_bytes(), ct)
                if u.path == "/tiles.pmtiles":
                    return self._tiles()
                if u.path == "/api/config":
                    return self._send(200, {"tomtom": bool(app.providers.tomtom), "tomtom_calls": app.providers.tomtom.calls if app.providers.tomtom else 0,
                                            "outliers": len(app.outliers)})
                if u.path == "/api/outliers":
                    return self._send(200, app.outliers)
                if u.path == "/api/search":
                    return self._send(200, search_places(app.args.search_db, q.get("q", "")))
                if u.path == "/api/route":
                    o = [float(q["olat"]), float(q["olon"])]
                    d = [float(q["dlat"]), float(q["dlon"])]
                    res = app.providers.route_all(o, d, q.get("mode", "car") if q.get("mode") in ("car", "truck") else "car",
                                                  q.get("depart"), q.get("tomtom") == "1")
                    if app.providers.tomtom:
                        res["tomtom_calls"] = app.providers.tomtom.calls
                    return self._send(200, res)
                self._send(404, {"error": "not found"})
            except (KeyError, ValueError):
                self._send(400, {"error": "bad request"})
            except BrokenPipeError:
                pass
            except Exception as e:
                self._send(500, {"error": type(e).__name__})

        def _tiles(self):
            f = Path(app.args.tiles)
            size = f.stat().st_size
            rng = range_of(self.headers.get("Range"), size)
            if self.headers.get("Range") and rng is None:
                return self._send(416, b"", "text/plain", {"Content-Range": f"bytes */{size}"})
            start, end = rng if rng else (0, size - 1)
            with open(f, "rb") as fh:
                fh.seek(start)
                body = fh.read(end - start + 1)
            extra = {"Accept-Ranges": "bytes"}
            if rng:
                extra["Content-Range"] = f"bytes {start}-{end}/{size}"
            self.send_response(206 if rng else 200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(body)))
            for k, v in extra.items():
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

    return H


class App:
    pass


def osrm_up(url):
    try:
        urllib.request.urlopen(url + "/route/v1/driving/-78.9,36.0;-78.91,36.01?overview=false", timeout=3)
        return True
    except urllib.error.HTTPError:
        return True  # it answered
    except Exception:
        return False


def ensure_osrm(a):
    """-> True when this process started osrm-routed (and must stop it)."""
    if osrm_up(a.osrm_url):
        return False
    subprocess.run([str(ROOT / "scripts/rq/routers.sh"), "start"], check=False)
    for _ in range(60):
        if osrm_up(a.osrm_url):
            return True
        time.sleep(0.5)
    print("warning: OSRM did not come up; its column will show an error", file=sys.stderr)
    return True


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--port", type=int, default=8194)
    ap.add_argument("--tomtom", action="store_true", help="enable TomTom Routing calls (off by default; see module docstring)")
    ap.add_argument("--graph", default=str(ROOT / "data/m5/north-carolina.graph"))
    ap.add_argument("--engine", default=str(ROOT / "engine/swift/LowbridgeEngine/.build/release/lowbridge-route"))
    ap.add_argument("--tiles", default=str(ROOT / "data/lb013/nc-z14.pmtiles"))
    ap.add_argument("--search-db", default=str(ROOT / "data/m8/north-carolina.search.sqlite"))
    ap.add_argument("--osrm-url", default="http://127.0.0.1:5101")
    ap.add_argument("--valhalla-config", default=str(ROOT / "data/lb192/valhalla/valhalla.json"))
    ap.add_argument("--report", default=str(ROOT / "results/rq/LB-192.md"))
    ap.add_argument("--report-csv", default=str(ROOT / "results/rq/LB-192.csv"))
    a = ap.parse_args()
    sys.path.insert(0, str(HERE))
    app = App()
    app.args = a
    app.outliers = load_outliers(a.report, a.report_csv)
    started_osrm = ensure_osrm(a)
    app.providers = Providers(a)
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), make_handler(app))
    print(f"http://127.0.0.1:{a.port}  (TomTom {'ON' if a.tomtom else 'off'}, {len(app.outliers)} outlier trips)", flush=True)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))  # kill <pid> also stops OSRM and the engine
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
        app.providers.close()
        if started_osrm:
            subprocess.run([str(ROOT / "scripts/rq/routers.sh"), "stop"], check=False)


if __name__ == "__main__":
    # `uv run scripts/rq/compare_page.py`: hand over to the LB-192 venv, which has shapely, pyproj and pyvalhalla.
    if os.environ.get("LB194_REEXEC") != "1" and VENV_PY.exists() and Path(sys.prefix).resolve() != VENV_PY.parent.parent.resolve():
        os.environ["LB194_REEXEC"] = "1"
        os.execv(str(VENV_PY), [str(VENV_PY), __file__, *sys.argv[1:]])
    main()
