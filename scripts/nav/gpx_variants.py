#!/usr/bin/env python3
"""NAV-17: variants of a 1 Hz GPX drive for the simulator (GPXDrive, -gpxDrive <file>).

  tunnel  <in> <out> <from_s> <to_s>      points between the two times are left out (a GPS dropout; the timestamps keep running)
  canyon  <in> <out> <from_s> <to_s> <m>  points in the window are moved <m> metres north with a good-looking accuracy of 12 m (multipath)
  garage  <in> <out> <to_s>               the first <to_s> seconds carry an accuracy of 120 m and up and wander
"""
import math, re, sys

PT = re.compile(r'<trkpt lat="([-\d.]+)" lon="([-\d.]+)"><time>([^<]+)</time></trkpt>')

def read(p):
    pts = PT.findall(open(p).read())
    return [(float(a), float(b), t) for a, b, t in pts]

def write(p, rows):
    with open(p, "w") as f:
        f.write('<?xml version="1.0"?><gpx version="1.1" creator="nav17"><trk><trkseg>\n')
        for lat, lon, t, acc in rows:
            f.write(f'<trkpt lat="{lat:.7f}" lon="{lon:.7f}"><time>{t}</time>' + (f'<extensions><acc>{acc}</acc></extensions>' if acc else '') + '</trkpt>\n')
        f.write('</trkseg></trk></gpx>\n')

def main(a):
    kind, src, dst = a[0], a[1], a[2]
    pts = read(src)
    rows = []
    for i, (lat, lon, t) in enumerate(pts):
        acc = None
        if kind == "tunnel" and float(a[3]) <= i < float(a[4]): continue
        if kind == "canyon" and float(a[3]) <= i < float(a[4]):
            lat += float(a[5]) / 110574; acc = 12 + (i - float(a[3]))
        if kind == "garage" and i < float(a[3]):
            lat += 80 * math.sin(i) / 110574; acc = 120 + 4 * i
        rows.append((lat, lon, t, acc))
    write(dst, rows)
    print(f"{kind}: {len(pts)} -> {len(rows)} points")

if __name__ == "__main__":
    main(sys.argv[1:])
