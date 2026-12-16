"""Write the guidance replay fixtures (app/Guidance/Tests/LowbridgeGuidanceTests/Drives/*.json) from engine routes on durham.graph.
Only needed to add or change a drive; the committed fixtures are what `swift test` replays. Then record the events:
  uv run python tests/regression/make_drives.py && (cd app/Guidance && LB_RECORD=1 swift test --filter DriveReplayTests)
drive 1: durham-drive.gpx (LB-027), one missed turn, so one reroute. 2: a clean 25 m/s drive. 3: a truck with one GPS outlier (no reroute)."""
import json, math, re, subprocess
from pathlib import Path

HERE = Path(__file__).parent
ROOT = HERE.parents[1]
OUT = ROOT / "app/Guidance/Tests/LowbridgeGuidanceTests/Drives"
EXE = ROOT / "engine/swift/LowbridgeEngine/.build/release/lowbridge-route"


def route(a, b, vehicle=None):
    # The drives are recorded GPX (or walked along the route), so they follow the speed-limit route: the fixtures are routed
    # without turn and intersection costs (#198 made them the default). With them on, the reroute of drive 1 no longer joins
    # the recorded track and the replay degenerates into a loop of off-route events.
    req = {"origin": {"lat": a[0], "lon": a[1]}, "destination": {"lat": b[0], "lon": b[1]}, "vehicle": vehicle,
           "options": {"intersection_costs": False}}
    out = subprocess.run([EXE, "route", HERE / "durham.graph", "-"], input=json.dumps(req), capture_output=True, text=True, check=True).stdout
    return json.loads(out)["route"]


def meters(a, b):
    return 111195 * math.hypot(a[0] - b[0], (a[1] - b[1]) * math.cos(math.radians(a[0])))


def walk(r, speed, glitch=None):
    """One fix per second along the route line, wobbling up to 4 m sideways; `glitch` = (fix index, metres east)."""
    pts = [(c[1], c[0]) for c in r["geometry"]["coordinates"]]
    out, carry = [pts[0]], 0.0
    for a, b in zip(pts, pts[1:]):
        d = meters(a, b)
        while carry + speed <= d:
            carry += speed
            t = carry / d
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
        carry -= d
    out.append(pts[-1])
    out = [(la + 4 * math.sin(i * 0.7) / 111195, lo) for i, (la, lo) in enumerate(out)]
    if glitch:
        i, m = glitch
        out[i] = (out[i][0], out[i][1] + m / (111195 * math.cos(math.radians(out[i][0]))))
    return out


def off_route_fix(r, fixes):
    """Index of the second fix in a row more than 40 m from the route line (what OffRouteDetector reports)."""
    pts = [(c[1], c[0]) for c in r["geometry"]["coordinates"]]

    def off(p):
        best = 1e9
        for a, b in zip(pts, pts[1:]):
            k = math.cos(math.radians(p[0])) * 111195
            ax, ay, bx, by = (a[1] - p[1]) * k, (a[0] - p[0]) * 111195, (b[1] - p[1]) * k, (b[0] - p[0]) * 111195
            dx, dy = bx - ax, by - ay
            t = min(max(-(ax * dx + ay * dy) / (dx * dx + dy * dy or 1), 0), 1)
            best = min(best, math.hypot(ax + t * dx, ay + t * dy))
        return best
    return next(i for i in range(1, len(fixes)) if off(fixes[i]) > 40 and off(fixes[i - 1]) > 40)


def gpx(name, fixes):
    rows = "\n".join(f'  <trkpt lat="{la:.6f}" lon="{lo:.6f}"/>' for la, lo in fixes)
    (OUT / f"{name}.gpx").write_text(f'<?xml version="1.0"?>\n<gpx version="1.1" creator="lowbridge make_drives.py">\n<trk><name>{name}</name><trkseg>\n{rows}\n</trkseg></trk>\n</gpx>\n')


def save(name, gpx_path, routes):
    (OUT / f"{name}.json").write_text(json.dumps({"gpx": gpx_path, "routes": routes, "expected": []}, separators=(",", ":")) + "\n")


OUT.mkdir(parents=True, exist_ok=True)
DEST = (35.9917, -78.9046)
a = [(float(la), float(lo)) for la, lo in re.findall(r'lat="([^"]*)" lon="([^"]*)"', (ROOT / "app/scripts/durham-drive.gpx").read_text())]
r0 = route(a[0], DEST)
i = off_route_fix(r0, a)
save("1-missed-turn", "../../../../scripts/durham-drive.gpx", [r0, route(a[i], DEST)])

r = route((36.0071, -78.9367), (36.0211, -78.9061))  # Duke Hospital to Northgate Mall
gpx("2-clean-25ms", walk(r, 25))
save("2-clean-25ms", "2-clean-25ms.gpx", [r])

truck = {"height_m": 3.96, "weight_kg": 9000, "hgv": True}
r = route((35.9945, -78.9065), (35.9740, -78.8990), truck)  # Durham Station to NC Central
gpx("3-truck-gps-outlier", walk(r, 12, glitch=(20, 120)))
save("3-truck-gps-outlier", "3-truck-gps-outlier.gpx", [r])
