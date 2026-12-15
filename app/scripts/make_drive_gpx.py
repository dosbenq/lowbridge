"""Write app/scripts/durham-drive.gpx: a 15 m/s drive along engine routes, with one missed turn (LB-027).
West Main St -> NC-147 exit 4A -> W Chapel Hill St, misses the right onto S Gregson St, keeps east 90 m on
W Chapel Hill St, then follows the engine's route from there (east, right onto Willard St) to the Durham Bulls park.
  uv run python app/scripts/make_drive_gpx.py <lowbridge-route binary> <graph>
"""
import datetime, json, math, subprocess, sys
from pathlib import Path

DEST, SPEED = (35.9917, -78.9046), 15.0


def route(a, b):
    req = json.dumps({"origin": {"lat": a[0], "lon": a[1]}, "destination": {"lat": b[0], "lon": b[1]}})
    out = subprocess.run([sys.argv[1], "route", sys.argv[2], "-"], input=req, capture_output=True, text=True, check=True).stdout
    return json.loads(out)["route"]


def meters(a, b):
    return 111195 * math.hypot(a[0] - b[0], (a[1] - b[1]) * math.cos(math.radians(a[0])))


main = route((36.0045, -78.9195), DEST)
turn = next(m for m in main["maneuvers"] if m["instruction"] == "Turn right onto South Gregson Street")
pts = [(c[1], c[0]) for c in main["geometry"]["coordinates"][: turn["geometry_index"] + 1]]
east = [(c[1], c[0]) for c in route(pts[-1], (35.9975, -78.9060))["geometry"]["coordinates"]]  # along W Chapel Hill St
done = 0.0
for a, b in zip(east, east[1:]):  # the missed turn: 90 m further east
    if done + meters(a, b) >= 90:
        t = (90 - done) / meters(a, b)
        pts.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
        break
    done += meters(a, b)
    pts.append(b)
pts += [(c[1], c[0]) for c in route(pts[-1], DEST)["geometry"]["coordinates"]][1:]

t, rows = datetime.datetime(2026, 12, 14, 12, 0, 0), []
for i, p in enumerate(pts):
    if i:
        t += datetime.timedelta(seconds=meters(pts[i - 1], p) / SPEED)
    rows.append(f'  <trkpt lat="{p[0]:.6f}" lon="{p[1]:.6f}"><time>{t.isoformat()}Z</time></trkpt>')
out = Path(__file__).with_name("durham-drive.gpx")
out.write_text('<?xml version="1.0"?>\n<gpx version="1.1" creator="lowbridge make_drive_gpx.py">\n<trk><name>Durham drive, one missed turn</name><trkseg>\n'
               + "\n".join(rows) + "\n</trkseg></trk>\n</gpx>\n")
print(f"{out}: {len(pts)} points, {sum(meters(a, b) for a, b in zip(pts, pts[1:])):.0f} m")
