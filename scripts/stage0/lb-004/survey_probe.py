"""LB-004 survey probe: records sizes, row counts, schemas and reachability of
candidate travel-time datasets without downloading them in full.

Usage: uv run --with certifi python -I survey_probe.py <out_json>
Uses only the standard library plus pyarrow (for parquet footers).
"""
import json
import os
import sys
import tempfile
import urllib.request
from datetime import datetime, timezone

import ssl

import pyarrow.parquet as pq

try:  # python.org builds on macOS may lack system CA certs
    import certifi
    ssl._create_default_https_context = lambda: ssl.create_default_context(cafile=certifi.where())
except ImportError:
    pass

UA = {"User-Agent": "lowbridge-survey/0.1"}


def head(url):
    """Follow redirects manually so each hop is recorded."""
    hops = []
    for _ in range(8):
        req = urllib.request.Request(url, method="HEAD", headers=UA)

        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, *a, **k):
                return None

        opener = urllib.request.build_opener(NoRedirect)
        try:
            r = opener.open(req, timeout=30)
            hops.append({"url": url, "status": r.status,
                         "content_length": r.headers.get("Content-Length")})
            return hops
        except urllib.error.HTTPError as e:
            hops.append({"url": url, "status": e.code,
                         "location": e.headers.get("Location")})
            loc = e.headers.get("Location")
            if e.code in (301, 302, 303, 307, 308) and loc:
                url = urllib.parse.urljoin(url, loc)
                continue
            return hops
        except Exception as e:  # network error
            hops.append({"url": url, "error": repr(e)})
            return hops
    return hops


def parquet_footer(url):
    """Read only the parquet footer via an HTTP range request."""
    n = int(head(url)[-1]["content_length"])
    tail = 1 << 18
    req = urllib.request.Request(url, headers={**UA, "Range": f"bytes={n - tail}-{n - 1}"})
    data = urllib.request.urlopen(req, timeout=60).read()
    with tempfile.NamedTemporaryFile(suffix=".parquet", delete=False) as f:
        f.seek(n - len(data))
        f.write(data)
        path = f.name
    try:
        md = pq.read_metadata(path)
        names = md.schema.names
    finally:
        os.unlink(path)
    loc = [c for c in names if any(s in c.lower() for s in ("location", "lat", "lon"))]
    dur = [c for c in names if any(s in c.lower() for s in ("datetime", "trip_time"))]
    return {"bytes": n, "rows": md.num_rows, "location_columns": loc, "time_columns": dur}


def socrata(view):
    base = "https://data.cityofchicago.org"
    meta = json.load(urllib.request.urlopen(urllib.request.Request(
        f"{base}/api/views/{view}.json", headers=UA), timeout=60))
    cnt = json.load(urllib.request.urlopen(urllib.request.Request(
        f"{base}/resource/{view}.json?$select=count(*)", headers=UA), timeout=60))
    sample = json.load(urllib.request.urlopen(urllib.request.Request(
        f"{base}/resource/{view}.json?$limit=1&$where=pickup_centroid_latitude%20IS%20NOT%20NULL",
        headers=UA), timeout=60))
    return {"name": meta.get("name"), "license": meta.get("license"),
            "rows": int(cnt[0]["count"]),
            "columns": [c["fieldName"] for c in meta["columns"]],
            "description_head": meta.get("description", "")[:400],
            "sample_pickup_centroid": {k: v for k, v in (sample[0] if sample else {}).items()
                                       if "centroid_l" in k}}


def main(out):
    res = {"probed_at_utc": datetime.now(timezone.utc).isoformat()}
    tlc = "https://d37ci6vzurychx.cloudfront.net/trip-data/"
    res["nyc_tlc"] = {}
    for f in ["yellow_tripdata_2015-01", "yellow_tripdata_2025-01",
              "green_tripdata_2025-01", "fhv_tripdata_2025-01", "fhvhv_tripdata_2025-01"]:
        try:
            res["nyc_tlc"][f] = parquet_footer(tlc + f + ".parquet")
        except Exception as e:
            res["nyc_tlc"][f] = {"error": repr(e)}
    res["chicago"] = {}
    for v in ["ajtu-isnz", "wrvz-psew", "6dvr-xwnh"]:
        try:
            res["chicago"][v] = socrata(v)
        except Exception as e:
            res["chicago"][v] = {"error": repr(e)}
    res["porto_uci_zip"] = head(
        "https://archive.ics.uci.edu/static/public/339/"
        "taxi+service+trajectory+prediction+challenge+ecml+pkdd+2015.zip")
    res["uber_movement"] = head("https://movement.uber.com/")
    res["geofabrik_portugal"] = head("https://download.geofabrik.de/europe/portugal-latest.osm.pbf")
    res["tdrive_sample_page"] = head(
        "https://www.microsoft.com/en-us/research/publication/t-drive-trajectory-data-sample/")
    with open(out, "w") as f:
        json.dump(res, f, indent=2)
    print(json.dumps(res, indent=2)[:6000])


if __name__ == "__main__":
    main(sys.argv[1])
