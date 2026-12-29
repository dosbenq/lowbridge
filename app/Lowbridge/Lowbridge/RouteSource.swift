import LowbridgeGuidance
import LowbridgeRegions
import MapLibre

/// Fills the looks' signature route source (`route` in Looks.swift, `lineMetrics: true`) with the live route:
/// features by `role`: `route` (the line still ahead; all of it before a drive), `done` (the part behind the car), `maneuver` (the short arrow through the upcoming turn), `arrow` (its head,
/// with `bearing`), `start`, `end` (while a route is previewed: `from`, a violet dot, and `goal`, a pin), `alt` (an alternative route, with its `index`; LB-050), `time` (a route's time bubble, with `index`), `moment` (a lane moment pin, with its number `n`; LB-072), `slow` (the stretch on which a Beginner slows down). Call again after every
/// style load: a look switch reloads the source. The `route`, `alt` and `maneuver` lines are drawn with their corners rounded.
enum RouteSource {
    static func apply(_ style: MLNStyle, line: [CLLocationCoordinate2D], next: Int?, start: CLLocationCoordinate2D?,
                      end: CLLocationCoordinate2D?, stops: [CLLocationCoordinate2D] = [], alts: [(index: Int, line: [CLLocationCoordinate2D])] = [],
                      moments: [(coord: CLLocationCoordinate2D, n: Int)] = [], pin: CLLocationCoordinate2D? = nil, slow: ClosedRange<Double>? = nil,
                      cut: TurnLaneCut? = nil, times: [MapView.TimeLabel] = [], dark: Bool = false, preview: Bool = false, driven_m: Double = 0, trail: [[CLLocationCoordinate2D]] = []) {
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
        for t in trail where t.count > 1 { polyline(t, "done") }  // roads driven on earlier routes of this drive, under the rest
        if line.count > 1 {
            let drawn = rounded(line)
            // At a city turn with lanes the lane path stands in for a stretch of the line, which is left out so it is not drawn twice.
            let gap = cut.flatMap { share(of: line, $0) }
            let kept: [ClosedRange<Double>] = gap.map { [0...$0.lowerBound, $0.upperBound...1] } ?? [0...1]
            var toDrive = kept
            let total: Double = driven_m > 0 ? zip(line, line.dropFirst()).reduce(0.0) { $0 + meters($1.0, $1.1) } : 0
            if total > 0 {
                let split = DrivenRoute.split(kept, at: min(driven_m / total, 1))
                toDrive = split.ahead
                for k in split.done { if let p = part(of: line, k, drawn: drawn) { polyline(p, "done") } }
            }
            if gap == nil && total == 0 { polyline(drawn.line, "route") }
            else { for k in toDrive { if let p = part(of: line, k, drawn: drawn) { polyline(p, "route") } } }
            if let slow {
                for k in toDrive where max(k.lowerBound, slow.lowerBound) < min(k.upperBound, slow.upperBound) {
                    guard let p = part(of: line, max(k.lowerBound, slow.lowerBound)...min(k.upperBound, slow.upperBound), drawn: drawn) else { continue }
                    if style.image(forName: "route-slow-mark") == nil { style.setImage(slowMark(), forName: "route-slow-mark") }
                    polyline(p, "slow")
                }
            }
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
        if let start { point(start, ["role": preview ? "from" : "start"]) }
        for s in stops { point(s, ["role": "stop"]) }
        for m in moments { point(m.coord, ["role": "moment", "n": m.n]) }  // LB-072
        if let end, preview {
            let name = "route-goal-\(dark)"
            if style.image(forName: name) == nil { style.setImage(goalPin(dark: dark), forName: name) }
            point(end, ["role": "goal", "icon": name])
        } else if let end { point(end, ["role": "end"]) }
        if let pin { point(pin, ["role": "pin"]) }  // NAV-21: the place on the card
        for t in times {
            let name = "route-time-\(t.text)-\(t.selected)-\(dark)"
            if style.image(forName: name) == nil { style.setImage(timeBubble(t.text, selected: t.selected, dark: dark), forName: name) }
            point(t.coordinate, ["role": "time", "icon": name, "index": t.index, "order": t.selected ? 1 : 0])
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }

    /// The line as drawn, and where each of its vertices went (`RouteSmoothing`).
    private static func rounded(_ c: [CLLocationCoordinate2D]) -> (line: [CLLocationCoordinate2D], at: [Int]) {
        let r = RouteSmoothing.roundCorners(c.map { (lat: $0.latitude, lon: $0.longitude) })
        return (r.line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, r.at)
    }

    /// The cut as shares of the line's length; nil when it does not fit the line.
    private static func share(of line: [CLLocationCoordinate2D], _ cut: TurnLaneCut) -> ClosedRange<Double>? {
        guard cut.index > 0, cut.index < line.count else { return nil }
        var along = [0.0]
        for i in 1..<line.count { along.append(along[i - 1] + meters(line[i - 1], line[i])) }
        let total = along[line.count - 1]
        guard total > 0 else { return nil }
        return max(along[cut.index] - cut.before_m, 0) / total ... min(along[cut.index] + cut.after_m, total) / total
    }

    /// The drawn line between two places of `line`, given as shares of its length (0 at the start, 1 at the end).
    private static func part(of line: [CLLocationCoordinate2D], _ r: ClosedRange<Double>, drawn: (line: [CLLocationCoordinate2D], at: [Int])) -> [CLLocationCoordinate2D]? {
        var along = [0.0]
        for i in 1..<line.count { along.append(along[i - 1] + meters(line[i - 1], line[i])) }
        let from = r.lowerBound * along[line.count - 1], to = r.upperBound * along[line.count - 1]
        guard to - from > 5, let i = along.firstIndex(where: { $0 > from }), i > 0, let j = along.lastIndex(where: { $0 <= to + 1 }) else { return nil }
        func at(_ m: Double, _ k: Int) -> CLLocationCoordinate2D {  // between vertices k - 1 and k
            let a = line[k - 1], b = line[k], t = (m - along[k - 1]) / max(along[k] - along[k - 1], 0.01)
            return .init(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t)
        }
        var out = [at(from, i)]
        if i <= j { out += drawn.line[drawn.at[i]...drawn.at[j]] }
        if j + 1 < line.count, to - along[j] > 1 { out.append(at(to, j + 1)) }
        return out.count > 1 ? out : nil
    }

    /// "3 min" in a rounded bubble with a tail that points at the line: violet with white text for the chosen route.
    private static func timeBubble(_ text: String, selected: Bool, dark: Bool) -> UIImage {
        let font = UIFont.systemFont(ofSize: 15, weight: .bold)
        let ink = selected ? UIColor.white : UIColor(hex: Theme.bubbleInk.hex(dark: dark))
        let fill = UIColor(hex: (selected ? Theme.goFill : Theme.panel).hex(dark: dark))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let t = (text as NSString).size(withAttributes: attributes)
        let box = CGRect(x: 4, y: 4, width: ceil(t.width) + 24, height: ceil(t.height) + 14)
        return UIGraphicsImageRenderer(size: CGSize(width: box.maxX + 4, height: box.maxY + 7)).image { ctx in
            let p = UIBezierPath(roundedRect: box, cornerRadius: 12)
            p.move(to: CGPoint(x: box.midX - 7, y: box.maxY)); p.addLine(to: CGPoint(x: box.midX, y: box.maxY + 7)); p.addLine(to: CGPoint(x: box.midX + 7, y: box.maxY)); p.close()
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor.black.withAlphaComponent(0.25).cgColor)
            fill.setFill(); p.fill()
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            (text as NSString).draw(at: CGPoint(x: box.minX + 12, y: box.minY + 7), withAttributes: attributes)
        }
    }

    /// The destination while a route is previewed: a violet pin with a flag; its tip is the place.
    private static func goalPin(dark: Bool) -> UIImage {
        let size = CGSize(width: 44, height: 52), head = CGRect(x: 5, y: 4, width: 34, height: 34)
        let fill = UIColor(hex: Theme.goFill.hex(dark: dark))
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let tip = CGPoint(x: size.width / 2, y: size.height), centre = CGPoint(x: head.midX, y: head.midY), r = head.width / 2
            // one outline: round the head the long way, then down to the tip
            let p = UIBezierPath(arcCenter: centre, radius: r, startAngle: .pi * 0.68, endAngle: .pi * 0.32, clockwise: true)
            p.addLine(to: CGPoint(x: tip.x, y: tip.y - 2)); p.close()
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            fill.setFill(); p.fill()
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.white.setStroke(); p.lineWidth = 3; p.lineJoinStyle = .round; p.stroke()
            let symbol = UIImage(systemName: "flag.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            if let symbol { symbol.draw(at: CGPoint(x: centre.x - symbol.size.width / 2, y: centre.y - symbol.size.height / 2)) }
        }
    }

    /// A small chevron that points along the route.
    private static func slowMark() -> UIImage {
        UIGraphicsImageRenderer(size: .init(width: 14, height: 16)).image { _ in
            let p = UIBezierPath()
            p.move(to: .init(x: 4, y: 3)); p.addLine(to: .init(x: 10, y: 8)); p.addLine(to: .init(x: 4, y: 13))
            p.lineWidth = 3; p.lineCapStyle = .round; p.lineJoinStyle = .round
            Theme.routeSlowMark.ui.setStroke(); p.stroke()
        }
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
