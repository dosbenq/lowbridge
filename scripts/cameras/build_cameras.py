#!/usr/bin/env python3
"""Official fixed speed camera lists -> app/Guidance/Sources/LowbridgeGuidance/Resources/speed-cameras.tsv.

  python3 scripts/cameras/build_cameras.py            # downloads the three lists and rewrites the file

Sources (public open data; the location, the direction watched and, where the list has it, the limit):
  Chicago            data.cityofchicago.org, "Speed Camera Locations" (4i42-qv3h), updated daily
  Montgomery County  MD police, "SpeedCameras_2024" feature layer (only rows marked Active)
  Baltimore          Department of Transportation, "ATVES_Speed_Cameras_Fixed" feature layer

One row per place: lat, lon, headings (degrees the watched traffic travels, comma separated, empty = not stated),
posted limit in mph (empty = not stated), source.
"""
import datetime
import json
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

OUT = Path(__file__).resolve().parents[2] / "app/Guidance/Sources/LowbridgeGuidance/Resources/speed-cameras.tsv"
CHICAGO = "https://data.cityofchicago.org/resource/4i42-qv3h.json?$limit=5000"
ARCGIS = "/query?where=1%3D1&outFields=*&outSR=4326&f=json&resultRecordCount=2000"
MONTGOMERY = "https://services2.arcgis.com/gEFt9c3jUfWMXCEP/arcgis/rest/services/SpeedCameras_2024/FeatureServer/1" + ARCGIS
BALTIMORE = "https://services3.arcgis.com/ZTvQ9NuONePFYofE/arcgis/rest/services/ATVES_Speed_Cameras_Fixed/FeatureServer/3" + ARCGIS
HEADING = {"N": 0, "NE": 45, "E": 90, "SE": 135, "S": 180, "SW": 225, "W": 270, "NW": 315}


def headings(*texts):
    """Degrees for every direction written like "WB", "SEB", "n/b" or "SB and NB" ("NB/SB")."""
    out = set()
    for t in texts:
        for d in re.findall(r"\b([NS]?[EW]|[NS])/?B\b", t or "", re.I):
            out.add(HEADING[d.upper()])
    return sorted(out)


def chicago(rows, today):
    for r in rows:
        if r.get("go_live_date", "")[:10] > today:
            continue
        yield float(r["latitude"]), float(r["longitude"]), headings(r.get("first_approach"), r.get("second_approach"), r.get("third_approach")), None


def montgomery(data):
    for f in data["features"]:
        a, g = f["attributes"], f["geometry"]
        if a.get("ActiveYN") == "Active":
            yield g["y"], g["x"], headings(a.get("Street_Name")), a.get("Speed_limit")


def baltimore(data):
    for f in data["features"]:
        yield f["geometry"]["y"], f["geometry"]["x"], headings(f["attributes"].get("Location")), None


def merge(sources):
    """Rows at one place (~10 m) from one source are one camera, with all their directions."""
    seen = {}
    for name, rows in sources:
        for lat, lon, h, limit in rows:
            if not (24 < lat < 50 and -125 < lon < -66):
                continue
            key = (name, round(lat, 4), round(lon, 4))
            if key in seen:
                old = seen[key]
                old[2] = sorted(set(old[2]) | set(h)) if old[2] and h else []
                old[3] = old[3] if old[3] == limit else None
            else:
                seen[key] = [lat, lon, h, limit, name]
    return sorted(seen.values(), key=lambda r: (r[4], r[0], r[1]))


def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "camera-list/1.0"}), timeout=120) as r:
        data = json.load(r)
    if isinstance(data, dict) and (data.get("error") or data.get("exceededTransferLimit")):
        sys.exit(f"incomplete answer from {urllib.parse.urlsplit(url).netloc}")
    return data


def main():
    today = datetime.date.today().isoformat()
    rows = merge([("chicago", chicago(fetch(CHICAGO), today)),
                  ("montgomery", montgomery(fetch(MONTGOMERY))),
                  ("baltimore", baltimore(fetch(BALTIMORE)))])
    head = f"# speed cameras from official open data, fetched {today} (scripts/cameras/build_cameras.py)\n# lat\tlon\theadings\tlimit_mph\tsource\n"
    body = "".join(f"{lat:.5f}\t{lon:.5f}\t{','.join(map(str, h))}\t{limit or ''}\t{src}\n" for lat, lon, h, limit, src in rows)
    OUT.write_text(head + body)
    print(len(rows), "cameras ->", OUT)


if __name__ == "__main__":
    main()
