"""Synthetic drives for the arrival-time replays (LB-053): 1 Hz GPX of an engine route driven at the route's own per-step
speeds times a slowly varying driver factor, so the real arrival differs from the engine's ETA.
  python3 app/scripts/make_eta_drives.py <route.json> <out.gpx> <seed> <base> [stops=P] [jam=A,B,F]
base: overall speed factor (1.1 = 10% faster than the engine). stops=P: probability of a 15-45 s stop at each turn (signals).
jam=A,B,F: between fractions A and B of the route the factor is multiplied by F (congestion). Fixes get 2 m of noise.
"""
import datetime, json, math, random, sys

route = json.load(open(sys.argv[1]))["route"]
rng = random.Random(int(sys.argv[3]))
base = float(sys.argv[4])
stops = next((float(a[6:]) for a in sys.argv[5:] if a.startswith("stops=")), 0.0)
jam = next((tuple(map(float, a[4:].split(","))) for a in sys.argv[5:] if a.startswith("jam=")), None)

pts = [(c[1], c[0]) for c in route["geometry"]["coordinates"]]
def meters(a, b): return 111195 * math.hypot(a[0] - b[0], (a[1] - b[1]) * math.cos(math.radians(a[0])))
along = [0.0]
for a, b in zip(pts, pts[1:]): along.append(along[-1] + meters(a, b))
total = along[-1]
ms = route["maneuvers"]
steps = [(along[m["geometry_index"]], m["distance_m"] / m["duration_s"] if m["duration_s"] > 0 else 0) for m in ms]
turns = {round(along[m["geometry_index"]]) for m in ms if m["type"] not in ("depart", "arrive")}

def at(s):
    i = max(min(next((k for k, d in enumerate(along) if d > s), len(along) - 1), len(along) - 1), 1)
    t = (s - along[i - 1]) / max(along[i] - along[i - 1], 1e-9)
    return (pts[i - 1][0] + t * (pts[i][0] - pts[i - 1][0]), pts[i - 1][1] + t * (pts[i][1] - pts[i - 1][1]))

s, noise, wait, k = 0.0, 0.0, 0, 0
t0 = datetime.datetime(2026, 12, 15, 12, 0, 0)
rows, nextturn = [], iter(sorted(turns))
stop_at = next(nextturn, None)
for sec in range(20000):
    lat, lon = at(s)
    lat += rng.gauss(0, 2) / 111195; lon += rng.gauss(0, 2) / (111195 * math.cos(math.radians(lat)))
    rows.append(f'<trkpt lat="{lat:.6f}" lon="{lon:.6f}"><time>{(t0 + datetime.timedelta(seconds=sec)).isoformat()}Z</time></trkpt>')
    if s >= total - 1: break
    if wait > 0: wait -= 1; continue
    noise = 0.97 * noise + rng.gauss(0, 0.025)
    f = base * math.exp(noise) * (jam[2] if jam and jam[0] <= s / total <= jam[1] else 1)
    v = [sp for d, sp in steps if d <= s][-1] or 10
    s = min(s + v * f, total)
    if stop_at is not None and s >= stop_at:
        if rng.random() < stops: wait = rng.randint(15, 45)
        stop_at = next(nextturn, None)
open(sys.argv[2], "w").write('<?xml version="1.0"?>\n<gpx version="1.1" creator="lowbridge make_eta_drives.py"><trk><trkseg>\n'
                             + "\n".join(rows) + "\n</trkseg></trk></gpx>\n")
print(f"{sys.argv[2]}: {len(rows)} fixes, {total / 1000:.1f} km, {len(rows)} s (engine {sum(m['duration_s'] for m in ms):.0f} s)")
