import LowbridgeRegions
import MapLibre

/// Fills the looks' signature route source (`route` in Looks.swift, `lineMetrics: true`) with the live route:
/// features by `role`: `route` (whole line), `maneuver` (the short arrow through the upcoming turn), `arrow` (its head,
/// with `bearing`), `start`, `end`, `alt` (an alternative route, with its `index`; LB-050), `moment` (a lane moment pin, with its number `n`; LB-072). Call again after every
/// style load: a look switch reloads the source. The `route`, `alt` and `maneuver` lines are drawn with their corners rounded.
enum RouteSource {
    static func apply(_ style: MLNStyle, line: [CLLocationCoordinate2D], next: Int?, start: CLLocationCoordinate2D?,
                      end: CLLocationCoordinate2D?, stops: [CLLocationCoordinate2D] = [], alts: [(index: Int, line: [CLLocationCoordinate2D])] = [],
                      moments: [(coord: CLLocationCoordinate2D, n: Int)] = [], pin: CLLocationCoordinate2D? = nil) {
        guard let src = style.source(withIdentifier: "route") as? MLNShapeSource else { return }
        var features: [MLNShape & MLNFeature] = []
        func polyline(_ c: [CLLocationCoordinate2D], _ role: String, _ index: Int = 0) {
            var c = c
            let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
            f.attributes = ["role": role, "index": index]; features.append(f)
        }
        func point(_ c: CLLocationCoordinate2D, _ attrs: [String: Any]) {
            let f = MLNPointFeature(); f.coordinate = c; f.attributes = attrs; features.append(f)
        }
        for a in alts where a.line.count > 1 { polyline(rounded(a.line).line, "alt", a.index) }
        if line.count > 1 {
            let drawn = rounded(line)
            polyline(drawn.line, "route")
            if let i = next, i > 0, i < line.count - 1 {  // a short arrow: 35 m before the turn to 45 m after; the line stays blue
                let j = drawn.at[i]  // the same turn on the drawn line, so the arrow lies on it
                let back = reach(Array(drawn.line[...j].reversed()), 35), ahead = reach(Array(drawn.line[j...]), 45)
                var arrow: [CLLocationCoordinate2D] = Array(back.reversed())
                arrow.append(contentsOf: ahead.dropFirst())
                if arrow.count > 1 {
                    polyline(arrow, "maneuver")
                    point(arrow[arrow.count - 1], ["role": "arrow", "bearing": bearing(arrow[arrow.count - 2], arrow[arrow.count - 1])])
                }
            }
        }
        if let start { point(start, ["role": "start"]) }
        for s in stops { point(s, ["role": "stop"]) }
        for m in moments { point(m.coord, ["role": "moment", "n": m.n]) }  // LB-072
        if let end { point(end, ["role": "end"]) }
        if let pin { point(pin, ["role": "pin"]) }  // NAV-21: the place on the card
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }

    /// The line as drawn, and where each of its vertices went (`RouteSmoothing`).
    private static func rounded(_ c: [CLLocationCoordinate2D]) -> (line: [CLLocationCoordinate2D], at: [Int]) {
        let r = RouteSmoothing.roundCorners(c.map { (lat: $0.latitude, lon: $0.longitude) })
        return (r.line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, r.at)
    }

    /// `line` from its first point, cut `m` metres along it (between two vertices where need be).
    private static func reach(_ line: [CLLocationCoordinate2D], _ m: Double) -> [CLLocationCoordinate2D] {
        var out = Array(line.prefix(1)), left = m
        for b in line.dropFirst() {
            let a = out[out.count - 1], d = meters(a, b)
            if d >= left {
                let t = left / d
                out.append(.init(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t))
                return out
            }
            if d > 0 { out.append(b); left -= d }
        }
        return out
    }

    private static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let k = cos(a.latitude * .pi / 180)
        return 111_195 * hypot(a.latitude - b.latitude, (a.longitude - b.longitude) * k)
    }

    private static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let d = atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180), b.latitude - a.latitude) * 180 / .pi
        return (d + 360).truncatingRemainder(dividingBy: 360).rounded()
    }
}
