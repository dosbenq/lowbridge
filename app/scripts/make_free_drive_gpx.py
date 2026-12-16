"""Write app/scripts/free-drive.gpx (LB-046): a recorded-style drive from scripts/drives/ as a plain GPX track, one fix per second.
Free drive has no route, so the app is not told where this goes; the horizon follows the road by itself. The default,
capital-blvd (6 km of Capital Blvd, Raleigh, 5 posted limits from 25 to 45 mph, signals, curves), passes
every kind of alert free drive shows.
  python3 -I app/scripts/make_free_drive_gpx.py [drives/<name>.csv] [out.gpx]
Play it with `SIM=<udid> app/scripts/play_drive.sh app/scripts/free-drive.gpx` and launch the app with no route: free drive starts
by itself after a few seconds. The car stops at the end; `-freedriveStop 20` ends free drive 20 s later (the default is 3 min).
"""
import datetime, sys
from pathlib import Path

here = Path(__file__).parent
src = Path(sys.argv[1]) if len(sys.argv) > 1 else here / "drives" / "capital-blvd.csv"
out = Path(sys.argv[2]) if len(sys.argv) > 2 else here / "free-drive.gpx"
t0, rows = datetime.datetime(2026, 12, 14, 12, 0, 0), []
for line in src.read_text().splitlines():
    if line.startswith("#") or line.startswith("t,"):
        continue
    f = line.split(",")  # t, lat, lon, course, speed, ...
    stamp = (t0 + datetime.timedelta(seconds=float(f[0]))).isoformat()
    rows.append(f'  <trkpt lat="{float(f[1]):.6f}" lon="{float(f[2]):.6f}"><time>{stamp}Z</time></trkpt>')
out.write_text('<?xml version="1.0"?>\n<gpx version="1.1" creator="lowbridge make_free_drive_gpx.py">\n<trk><name>Free drive, '
               + src.stem + '</name><trkseg>\n' + "\n".join(rows) + "\n</trkseg></trk>\n</gpx>\n")
print(f"{out.name}: {len(rows)} points")
