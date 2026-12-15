"""Write app/scripts/drives/*.csv: noisy GPS drives with ground truth, for map matching (LB-049).
Each drive follows engine routes through waypoints (the true path), sampled once a second at each leg's speed, with
  position noise: drift that wanders over tens of seconds (AR(1), 5 m per axis), a stretch of poor signal (15 m),
                  2% outliers (25 m);
  course noise 6 degrees (none below 3 m/s), speed noise 0.5 m/s; two dropouts of 8 to 15 s.
The planned route (first to last waypoint) is the route guidance follows; `on_plan` marks true points on it.
  uv run python app/scripts/make_match_drives.py <lowbridge-route binary> <graph> [seed base, default 49] [out dir] [names]
`names` (comma-separated) writes only those drives, e.g. i85-missed-exit-durham for tests/regression/durham.graph, which
holds only the drives inside its bbox (durham-147, chapel-hill-blvd, i85-missed-exit-durham).
Other seed bases (1049, 2049 in LB-049 and LB-106) go to another directory, for MatchDrivesTests' LOWBRIDGE_DRIVES.
"""
import csv, json, math, random, subprocess, sys
from pathlib import Path

# name: (waypoints of the true path, planned origin and destination). Waypoints between the ends force a deviation.
DRIVES = {
    # Westbound Durham-Chapel Hill Blvd; detours along its service road (20 m away) via Tower Blvd, then under the
    # US 15-501 freeway interchange. The plan stays on the boulevard.
    "chapel-hill-blvd": ([(35.97269, -78.94200), (35.97098, -78.95364), (35.96424, -78.97219)], None),
    # Wade Ave ramp onto Capital Blvd, north past service roads 13 to 21 m away, the exit and merge at its north end.
    "capital-blvd": ([(35.7935, -78.6455), (35.8120, -78.6100)], None),
    # Fordham Blvd (US 15-501) next to Christopher Road (15 to 33 m), then the exit at Ephesus Church Road.
    "fordham-blvd": ([(35.9035, -79.0300), (35.9370, -79.0175)], None),
    # On-ramp to I-85 beside the Interpike Road frontage road (1.7 km, 23 m away); the plan takes exit 183,
    # the car misses it and stays on I-85.
    "i85-missed-exit": ([(36.0410, -78.8240), (36.06128, -78.79009)], ((36.0410, -78.8240), (36.0590, -78.7900))),
    # The LB-027 drive (durham-drive.gpx): NC-147 exit 4A, then a missed right turn.
    "durham-147": (None, ((36.004622, -78.919453), (35.9917, -78.9046))),
    # i85-missed-exit cut to the Durham regression graph (tests/regression/durham.graph, #107), so CI can run it: I-85 / US-15
    # / US-70 east from the US-15-501 merge. The plan takes exit 177 (US-15 Business); the car misses it and stays on I-85.
    # Last in the list, so the seeds of the drives above do not change.
    "i85-missed-exit-durham": ([(36.0279, -78.9204), (36.0302, -78.8452)], ((36.0279, -78.9204), (36.0150, -78.8900))),
}
SPEED_MIN = 4.0


def route(a, b, heading=None):
    req = {"origin": {"lat": a[0], "lon": a[1]}, "destination": {"lat": b[0], "lon": b[1]}}
    if heading is not None:
        req["start_heading_deg"] = heading
    out = subprocess.run([sys.argv[1], "route", sys.argv[2], "-"], input=json.dumps(req), capture_output=True, text=True, check=True).stdout
    return json.loads(out)["route"]


def meters(a, b):
    return 111195 * math.hypot(a[0] - b[0], (a[1] - b[1]) * math.cos(math.radians(a[0])))


def bearing(a, b):
    return math.degrees(math.atan2((b[1] - a[1]) * math.cos(math.radians(a[0])), b[0] - a[0])) % 360


def legs(r):
    """Route points and the speed of the stretch that starts at each point (the maneuver leg's average)."""
    pts = [(c[1], c[0]) for c in r["geometry"]["coordinates"]]
    ms, speed = r["maneuvers"], []
    for i in range(len(pts)):
        k = max(j for j, m in enumerate(ms) if m["geometry_index"] <= i or j == 0)
        m = ms[k]
        speed.append(max(m["distance_m"] / m["duration_s"], SPEED_MIN) if m["duration_s"] > 0 else SPEED_MIN)
    return pts, speed


def true_path(wps):
    pts, speed = [], []
    for a, b in zip(wps, wps[1:]):
        h = bearing(pts[-2], pts[-1]) if len(pts) > 1 else None
        p, s = legs(route(pts[-1] if pts else a, b, h))
        pts += p[1:] if pts else p
        speed += s[1:] if speed else s
    return pts, speed


def gpx_path(path):
    import re
    pts = [(float(a), float(b)) for a, b in re.findall(r'lat="([^"]*)" lon="([^"]*)"', path.read_text())]
    return pts, [15.0] * len(pts)


def on_line(p, brg, line):
    for a, b in zip(line, line[1:]):
        k = math.cos(math.radians(p[0])) * 111195
        ax, ay, bx, by = (a[1] - p[1]) * k, (a[0] - p[0]) * 111195, (b[1] - p[1]) * k, (b[0] - p[0]) * 111195
        dx, dy = bx - ax, by - ay
        l2 = dx * dx + dy * dy
        t = min(max(-(ax * dx + ay * dy) / l2, 0), 1) if l2 > 0 else 0
        d = math.hypot(ax + t * dx, ay + t * dy)
        ang = abs(bearing(a, b) - brg) % 360
        if d < 3 and min(ang, 360 - ang) < 45:
            return True
    return False


def sample(pts, speed):
    """One true position a second: (t, lat, lon, bearing, speed)."""
    out, i, along, t = [], 0, 0.0, 0
    while i < len(pts) - 1:
        seg = meters(pts[i], pts[i + 1])
        if along > seg or seg == 0:
            along -= seg; i += 1; continue
        f = along / seg
        p = (pts[i][0] + f * (pts[i + 1][0] - pts[i][0]), pts[i][1] + f * (pts[i + 1][1] - pts[i][1]))
        out.append((t, p[0], p[1], bearing(pts[i], pts[i + 1]), speed[i]))
        along += speed[i]; t += 1
    return out


def noisy(truth, seed):
    rng = random.Random(seed)
    n = len(truth)
    drops = set()
    for _ in range(2):
        s = rng.randrange(10, max(n - 20, 11)); drops |= set(range(s, s + rng.randint(8, 15)))
    poor = rng.randrange(10, max(n - 40, 11))
    bx = by = 0.0
    rows = []
    for k, (t, lat, lon, brg, v) in enumerate(truth):
        sigma = 15.0 if poor <= k < poor + 30 else 5.0
        bx = 0.9 * bx + rng.gauss(0, sigma * math.sqrt(1 - 0.81)); by = 0.9 * by + rng.gauss(0, sigma * math.sqrt(1 - 0.81))
        ex, ey = bx, by
        if rng.random() < 0.02:
            ex += rng.gauss(0, 25); ey += rng.gauss(0, 25)
        if k in drops:
            continue
        sp = max(v + rng.gauss(0, 0.5), 0)
        course = (brg + rng.gauss(0, 6)) % 360 if sp >= 3 else -1
        rows.append((t, lat + ey / 111195, lon + ex / (111195 * math.cos(math.radians(lat))), course, sp, lat, lon, brg))
    return rows


def main():
    base = int(sys.argv[3]) if len(sys.argv) > 3 else 49
    out = Path(sys.argv[4]) if len(sys.argv) > 4 else Path(__file__).with_name("drives")
    out.mkdir(parents=True, exist_ok=True)
    only = sys.argv[5].split(",") if len(sys.argv) > 5 else list(DRIVES)
    for seed, (name, (wps, plan_ends)) in enumerate(DRIVES.items()):
        if name not in only:
            continue
        # the LB-027 track is already a true path
        pts, speed = true_path(wps) if wps else gpx_path(Path(__file__).with_name("durham-drive.gpx"))
        plan_ends = plan_ends or (wps[0], wps[-1])
        plan = [(c[1], c[0]) for c in route(*plan_ends)["geometry"]["coordinates"]]
        rows = [r + (int(on_line((r[5], r[6]), r[7], plan)),) for r in noisy(sample(pts, speed), base + seed)]
        with open(out / f"{name}.csv", "w", newline="") as f:
            f.write(f"# plan {plan_ends[0][0]},{plan_ends[0][1]},{plan_ends[1][0]},{plan_ends[1][1]}\n")
            w = csv.writer(f, lineterminator="\n")
            w.writerow(["t", "lat", "lon", "course", "speed", "true_lat", "true_lon", "true_bearing", "on_plan"])
            for r in rows:
                w.writerow([r[0], f"{r[1]:.6f}", f"{r[2]:.6f}", f"{r[3]:.0f}", f"{r[4]:.1f}", f"{r[5]:.7f}", f"{r[6]:.7f}", f"{r[7]:.0f}", r[8]])
        off = sum(1 for r in rows if not r[8])
        print(f"{name}: {len(rows)} fixes, {sum(meters(a, b) for a, b in zip(pts, pts[1:])):.0f} m, {off} fixes off the plan")


main()
