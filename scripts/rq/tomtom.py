"""LB-196: TomTom Routing API as a reference router for scripts/rq/compare.py. Standard library only.

Terms (TomTom developer terms, clause 11.4, as read by the owner 2026-12-15): Results may not be cached or stored, except
client-side caching while Cache-Control allows, for no longer than max-age. So this module keeps nothing: each response is
parsed in memory and handed back to the caller, which keeps only aggregates. Nothing is written to disk, logged, or printed,
and request URLs (which carry the key) are never part of an exception message.

Key: read from ~/.config/lowbridge/tomtom.key inside the process, sent as the `key` query parameter (the TomTom-Api-Key header
was rejected by the classic Routing API on 2026-12-15).

Budget: every HTTP attempt, retries included, is counted; a hard cap raises BudgetExhausted before the next attempt.
"""
import json
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

KEY_FILE = Path.home() / ".config/lowbridge/tomtom.key"
ROUTING_URL = "https://api.tomtom.com/routing/1/calculateRoute/{locs}/json"
MAX_CALLS = 950  # the 500-trip run must stay under 1,000 API calls including retries
MAX_ATTEMPTS = 4  # per request
RETRY_STATUS = (429, 500, 502, 503, 504)
TIMEOUT_S = 30


class BudgetExhausted(RuntimeError):
    pass


class TomTomError(RuntimeError):
    pass


def read_key(path=KEY_FILE):
    return Path(path).read_text().strip()


def routing_url(key, origin, dest, *, traffic, depart_at=None, truck=None):
    """origin, dest: (lat, lon). Locations are joined with a colon: lat,lon:lat,lon."""
    locs = "%.6f,%.6f:%.6f,%.6f" % (origin[0], origin[1], dest[0], dest[1])
    params = {"key": key, "traffic": "true" if traffic else "false", "computeTravelTimeFor": "all",
              "routeType": "fastest", "routeRepresentation": "polyline", "travelMode": "car"}
    if truck:  # LB-192 truck profile (metres, kg)
        params.update({"travelMode": "truck", "vehicleCommercial": "true", "vehicleHeight": truck["height_m"],
                       "vehicleWidth": truck["width_m"], "vehicleLength": truck["length_m"],
                       "vehicleWeight": truck["weight_kg"], "vehicleAxleWeight": truck["axle_load_kg"]})
    if depart_at:
        params["departAt"] = depart_at
    return ROUTING_URL.format(locs=locs) + "?" + urllib.parse.urlencode(params)


def parse_route(j):
    """calculateRoute JSON -> {"time_s", "km", "line": [(lon, lat)], "no_traffic_s", "historic_s"} or None."""
    try:
        r = j["routes"][0]
        s = r["summary"]
        line = [(p["longitude"], p["latitude"]) for leg in r["legs"] for p in leg["points"]]
        return {"time_s": float(s["travelTimeInSeconds"]), "km": float(s["lengthInMeters"]) / 1000, "line": line,
                "no_traffic_s": _opt(s.get("noTrafficTravelTimeInSeconds")),
                "historic_s": _opt(s.get("historicTrafficTravelTimeInSeconds"))}
    except (KeyError, IndexError, TypeError, ValueError):
        return None


def _opt(v):
    return None if v is None else float(v)


class TomTomClient:
    """Counts every attempt against max_calls. opener and sleep are injectable for tests."""

    def __init__(self, key, *, opener=urllib.request.urlopen, sleep=time.sleep, max_calls=MAX_CALLS):
        self._key = key
        self._open = opener
        self._sleep = sleep
        self.max_calls = max_calls
        self.calls = 0
        self.retries = 0

    def _scrub(self, text):
        return str(text).replace(self._key, "***") if self._key else str(text)

    def get_json(self, url):
        """GET with backoff on 429 and 5xx (Retry-After honoured). Raises TomTomError or BudgetExhausted."""
        for attempt in range(MAX_ATTEMPTS):
            if self.calls >= self.max_calls:
                raise BudgetExhausted("TomTom call budget reached")
            self.calls += 1
            try:
                with self._open(url, timeout=TIMEOUT_S) as r:
                    return json.loads(r.read().decode("utf-8"))
            except urllib.error.HTTPError as e:  # the status only: the message would not name the key, but keep it out anyway
                if e.code not in RETRY_STATUS or attempt == MAX_ATTEMPTS - 1:
                    raise TomTomError("TomTom HTTP %d" % e.code) from None
                wait = _retry_after(e) or 2 ** attempt
            except (urllib.error.URLError, OSError, ValueError) as e:
                if attempt == MAX_ATTEMPTS - 1:
                    raise TomTomError(self._scrub("TomTom %s" % type(e).__name__)) from None
                wait = 2 ** attempt
            self.retries += 1
            self._sleep(min(wait, 60))
        raise TomTomError("TomTom retries exhausted")

    def route(self, origin, dest, *, traffic, depart_at=None, truck=None):
        """-> parsed route dict, or None when TomTom returns no route. Raises TomTomError / BudgetExhausted."""
        url = routing_url(self._key, origin, dest, traffic=traffic, depart_at=depart_at, truck=truck)
        return parse_route(self.get_json(url))


def _retry_after(e):
    try:
        return min(float(e.headers.get("Retry-After", "")), 60.0)
    except (TypeError, ValueError, AttributeError):
        return None


def tomtom_provider(client, *, truck_profile=None, depart_at=None):
    """compare.py provider: trip -> {"time_s", "km", "line", "typical_s"} or None.

    One call per trip, traffic=false. time_s is the traffic-off time (noTrafficTravelTimeInSeconds when TomTom returns it).
    typical_s is the historic-traffic time for depart_at when TomTom returns it on this call, else None.
    Trucks go to TomTom as travelMode=truck with the LB-192 profile; the caller decides which trips get truck mode.
    """
    def route(t):
        o = (t["origin"]["lat"], t["origin"]["lon"])
        d = (t["destination"]["lat"], t["destination"]["lon"])
        truck = truck_profile if t["mode"] == "truck" else None
        r = client.route(o, d, traffic=False, depart_at=depart_at, truck=truck)
        if r is None:
            return None
        off = r["no_traffic_s"] if r["no_traffic_s"] is not None else r["time_s"]
        return {"time_s": off, "km": r["km"], "line": r["line"], "typical_s": r["historic_s"]}
    return route
