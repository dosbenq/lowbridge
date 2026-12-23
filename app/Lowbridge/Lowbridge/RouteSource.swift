import MapLibre

/// Fills the looks' signature route source (`route` in Looks.swift, `lineMetrics: true`) with the live route:
/// features by `role`: `route` (whole line), `maneuver` (stretch around the upcoming turn), `arrow` (its head,
/// with `bearing`), `start`, `end`, `alt` (an alternative route, with its `index`; LB-050), `moment` (a lane moment pin, with its number `n`; LB-072). Call again after every
/// style load: a look switch reloads the source.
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
        for a in alts where a.line.count > 1 { polyline(a.line, "alt", a.index) }
        if line.count > 1 {
            polyline(line, "route")
            if let i = next, i > 0, i < line.count - 1 {  // 150 m before the turn to 220 m after, as in LB-021's sample
                var lo = i, hi = i
                while lo > 0 && meters(line[lo], line[i]) < 150 { lo -= 1 }
                while hi < line.count - 1 && meters(line[hi], line[i]) < 220 { hi += 1 }
                polyline(Array(line[lo...hi]), "maneuver")
                point(line[hi], ["role": "arrow", "bearing": bearing(line[hi - 1], line[hi])])
            }
        }
        if let start { point(start, ["role": "start"]) }
        for s in stops { point(s, ["role": "stop"]) }
        for m in moments { point(m.coord, ["role": "moment", "n": m.n]) }  // LB-072
        if let end { point(end, ["role": "end"]) }
        if let pin { point(pin, ["role": "pin"]) }  // NAV-21: the place on the card
        src.shape = MLNShapeCollectionFeature(shapes: features)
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
