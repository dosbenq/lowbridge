"""NAV-3: aggregates of public US speed measurements that the typical-speed table is computed from -> ml/typical/sources.json. No key, no TomTom.

  python3 ml/typical/fetch_sources.py

- FHWA "Monthly NHS Traffic Speed" (US Government work, public domain): national median speeds of passenger vehicles on the National Highway System by
  functional system and urban/rural area, weekdays 7-8 (AM) and 16-17 (PM).
- City of Austin Bluetooth travel sensors, Chicago Traffic Tracker (bus GPS on arterials), NYC DOT traffic speeds (mostly expressways): open data
  of the three cities, used only for the shape of the day (speed by hour relative to midday), never for a level.
Every query is a server-side aggregate: no record is downloaded.
"""
import csv
import io
import json
import urllib.parse
import urllib.request
from pathlib import Path

OUT = Path(__file__).with_name("sources.json")
FHWA = "https://datahub.transportation.gov/resource/ra4w-8xud.csv"
AUSTIN = "https://datahub.austintexas.gov/resource/v7zg-5jg9.csv"
CHICAGO = "https://data.cityofchicago.org/resource/4g9f-3jbs.csv"
NYC = "https://data.cityofnewyork.us/resource/i4gi-tjb9.csv"
DOW = {"weekday": "between 1 and 5", "weekend": "in (0, 6)"}
SPAN = {"austin": ("2017-10-02", "2017-10-29"), "nyc": ("2026-10-05", "2026-10-18")}


def query(url, soql):
    with urllib.request.urlopen(url + "?" + urllib.parse.urlencode({"$query": " ".join(soql.split())}), timeout=600) as r:
        return list(csv.DictReader(io.StringIO(r.read().decode())))


def main():
    out = {"queries": {}, "fhwa_mph": {}, "hourly_mph": {}}

    def run(name, url, soql):
        out["queries"][name] = {"url": url, "soql": " ".join(soql.split())}
        rows = query(url, soql)
        print(name, len(rows), flush=True)
        return rows
    for r in run("fhwa", FHWA, """select f_system, area, time_period, avg(median_speed) as mph, count(*) as months where vehicle_type = 'Passenger' and year = '2025'
                 group by f_system, area, time_period order by f_system, area, time_period"""):
        out["fhwa_mph"].setdefault(f"{r['f_system']} {r['area']}", {})[r["time_period"]] = round(float(r["mph"]), 2)
    for day, dow in DOW.items():
        a, b = SPAN["austin"]
        rows = run(f"austin_{day}", AUSTIN, f"""select date_extract_hh(timestamp) as h, sum(segment_length_miles) as mi, sum(average_travel_time_seconds) as s, count(*) as n
                   where timestamp between '{a}T00:00:00' and '{b}T23:59:59' and number_samples >= 3 and date_extract_dow(timestamp) {dow} group by h order by h""")
        out["hourly_mph"][f"austin_{day}"] = {int(r["h"]): round(float(r["mi"]) / float(r["s"]) * 3600, 2) for r in rows}
        a, b = SPAN["nyc"]
        for part, where in (("dense", "in ('Bronx', 'Brooklyn', 'Queens')"), ("suburban", "= 'Staten Island'")):  # Manhattan's links are partly streets
            rows = run(f"nyc_{part}_{day}", NYC, f"""select date_extract_hh(data_as_of) as h, avg(speed::number) as mph, count(*) as n where data_as_of between '{a}T00:00:00'
                       and '{b}T23:59:59' and speed != '0' and borough {where} and date_extract_dow(data_as_of) {dow} group by h order by h""")
            out["hourly_mph"][f"nyc_{part}_{day}"] = {int(r["h"]): round(float(r["mph"]), 2) for r in rows}
        rows = run(f"chicago_{day}", CHICAGO, f"""select hour, avg(speed) as mph, count(*) as n where speed > 0 and day_of_week {'between 2 and 6' if day == 'weekday' else 'in (1, 7)'} and month = 10
                   group by hour order by hour""")
        out["hourly_mph"][f"chicago_{day}"] = {int(r["hour"]): round(float(r["mph"]), 2) for r in rows}
    OUT.write_text(json.dumps(out, indent=1) + "\n")


if __name__ == "__main__":
    main()
