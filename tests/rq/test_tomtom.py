"""LB-196: scripts/rq/tomtom.py against fake responses. No network, no real key."""
import io
import json
import re
import sys
import urllib.error
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/rq"))
import tomtom as tt  # noqa: E402

FAKE_KEY = "fake-key-for-tests-123"
TRUCK = {"height_m": 4.11, "width_m": 2.59, "length_m": 21.9, "weight_kg": 36287, "axle_load_kg": 9070}


class FakeResp(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


def ok_body(travel=900, no_traffic=800, historic=850):
    return json.dumps({"routes": [{"summary": {"travelTimeInSeconds": travel, "lengthInMeters": 12345,
                                               "noTrafficTravelTimeInSeconds": no_traffic,
                                               "historicTrafficTravelTimeInSeconds": historic},
                                   "legs": [{"points": [{"latitude": 35.9, "longitude": -78.6},
                                                        {"latitude": 35.95, "longitude": -78.65}]}]}]}).encode()


class Script:
    """Fake urlopen: replays a list of responses (bytes) or exceptions, recording each URL."""

    def __init__(self, *items):
        self.items = list(items)
        self.urls = []

    def __call__(self, url, timeout=None):
        self.urls.append(url)
        item = self.items.pop(0)
        if isinstance(item, BaseException):
            raise item
        return FakeResp(item)


def http_error(code, headers=None):
    return urllib.error.HTTPError("https://example.invalid", code, "x", headers or {}, io.BytesIO(b""))


def test_url_joins_locations_with_colon_and_uses_key_parameter():
    u = tt.routing_url(FAKE_KEY, (35.1, -78.2), (36.05, -79.5), traffic=False, depart_at="2026-12-16T10:00:00-05:00")
    assert "/calculateRoute/35.100000,-78.200000:36.050000,-79.500000/json?" in u
    assert "key=" + FAKE_KEY in u
    assert "traffic=false" in u and "computeTravelTimeFor=all" in u
    assert "travelMode=car" in u and "departAt=" in u


def test_truck_mode_sends_the_lb192_profile():
    u = tt.routing_url(FAKE_KEY, (35.1, -78.2), (36.05, -79.5), traffic=False, truck=TRUCK)
    assert "travelMode=truck" in u and "vehicleCommercial=true" in u
    assert "vehicleHeight=4.11" in u and "vehicleWeight=36287" in u and "vehicleAxleWeight=9070" in u


def test_parse_route_keeps_traffic_off_and_historic_times_and_polyline():
    r = tt.parse_route(json.loads(ok_body()))
    assert r == {"time_s": 900.0, "km": 12.345, "line": [(-78.6, 35.9), (-78.65, 35.95)], "no_traffic_s": 800.0, "historic_s": 850.0}
    assert tt.parse_route({"routes": []}) is None


def test_429_then_success_counts_two_calls_and_honours_retry_after():
    sleeps = []
    script = Script(http_error(429, {"Retry-After": "3"}), ok_body())
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=sleeps.append)
    r = c.route((35.1, -78.2), (36.05, -79.5), traffic=False)
    assert r["time_s"] == 900.0
    assert c.calls == 2 and c.retries == 1 and sleeps == [3.0]


def test_backoff_without_retry_after_is_exponential_and_bounded():
    sleeps = []
    script = Script(http_error(503), http_error(503), http_error(503), http_error(503))
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=sleeps.append)
    with pytest.raises(tt.TomTomError):
        c.route((35.1, -78.2), (36.05, -79.5), traffic=False)
    assert c.calls == tt.MAX_ATTEMPTS == 4
    assert sleeps == [1, 2, 4]


def test_client_errors_are_not_retried():
    script = Script(http_error(400), ok_body())
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=lambda s: None)
    with pytest.raises(tt.TomTomError, match="HTTP 400"):
        c.route((35.1, -78.2), (36.05, -79.5), traffic=False)
    assert c.calls == 1


def test_error_text_never_contains_the_key():
    # an exception that (wrongly) carries the URL with the key must come out scrubbed
    leaky = OSError("could not reach https://api.tomtom.com/x?key=" + FAKE_KEY)
    script = Script(leaky, leaky, leaky, leaky)
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=lambda s: None)
    with pytest.raises(tt.TomTomError) as info:
        c.route((35.1, -78.2), (36.05, -79.5), traffic=False)
    assert FAKE_KEY not in str(info.value)
    assert "OSError" in str(info.value)


def test_budget_counts_retries_and_stops_before_the_next_attempt():
    script = Script(http_error(429), http_error(429), ok_body())
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=lambda s: None, max_calls=2)
    with pytest.raises(tt.BudgetExhausted):
        c.route((35.1, -78.2), (36.05, -79.5), traffic=False)
    assert c.calls == 2 and len(script.urls) == 2


def test_provider_returns_traffic_off_time_and_typical_time_from_one_call():
    script = Script(ok_body(travel=900, no_traffic=800, historic=850))
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=lambda s: None)
    route = tt.tomtom_provider(c, depart_at="2026-12-16T10:00:00-05:00")
    trip = {"mode": "car", "origin": {"lat": 35.1, "lon": -78.2}, "destination": {"lat": 36.05, "lon": -79.5}}
    got = route(trip)
    assert got["time_s"] == 800.0 and got["typical_s"] == 850.0 and got["km"] == 12.345
    assert c.calls == 1 and "traffic=false" in script.urls[0]


def test_provider_sends_truck_trips_as_truck():
    script = Script(ok_body())
    c = tt.TomTomClient(FAKE_KEY, opener=script, sleep=lambda s: None)
    route = tt.tomtom_provider(c, truck_profile=TRUCK)
    route({"mode": "truck", "origin": {"lat": 35.1, "lon": -78.2}, "destination": {"lat": 36.05, "lon": -79.5}})
    assert "travelMode=truck" in script.urls[0]


def test_no_disk_writes_in_the_module():
    src = (ROOT / "scripts/rq/tomtom.py").read_text()
    assert not re.search(r"(?<![\w.])open\(", src)  # the builtin only; self._open is the injected opener
    for banned in ("print(", "logging", ".write"):
        assert banned not in src, banned
