import CoreLocation
import LowbridgeEngine

/// Where the car is on the route after one GPS fix.
struct GuidanceProgress: Equatable {
    var snapped: CLLocationCoordinate2D  // the fix moved onto the route line
    var bearing: Double                  // route direction there, degrees from north
    var offset_m: Double                 // raw fix to the line
    var step: Int                        // index of the upcoming maneuver
    var toStep_m: Double, toStep_s: Double
    var remaining_m: Double, remaining_s: Double
    var arrived: Bool { toStep_m < 20 && remaining_m < 20 }
    static func == (a: Self, b: Self) -> Bool {
        a.snapped.latitude == b.snapped.latitude && a.snapped.longitude == b.snapped.longitude && a.step == b.step && a.offset_m == b.offset_m
    }
}

/// Snaps fixes to a route line and finds the upcoming maneuver. The search runs forward from the last snap
/// (a window of about 600 m), so a fix never jumps to a parallel or later stretch of the same route.
struct RouteTracker {
    let route: Route
    let line: [CLLocationCoordinate2D]
    private let along: [Double]  // distance along the line to each vertex, m
    private var seg = 0          // segment (line[seg] to line[seg + 1]) of the last snap

    init(route: Route, line: [CLLocationCoordinate2D]) {
        self.route = route
        self.line = line
        var d = [0.0]
        for i in line.indices.dropFirst() { d.append(d[i - 1] + Self.meters(line[i - 1], line[i])) }
        along = d
    }

    mutating func update(_ fix: CLLocationCoordinate2D) -> GuidanceProgress? {
        guard line.count > 1 else { return nil }
        let k = cos(fix.latitude * .pi / 180) * 111_195
        func xy(_ c: CLLocationCoordinate2D) -> (Double, Double) { ((c.longitude - fix.longitude) * k, (c.latitude - fix.latitude) * 111_195) }
        var best = (d: Double.infinity, i: seg, t: 0.0)
        var i = max(seg - 2, 0)
        while i < line.count - 1 && (i <= seg || along[i] - along[seg] < 600) {
            let (ax, ay) = xy(line[i]), (bx, by) = xy(line[i + 1])
            let (dx, dy) = (bx - ax, by - ay), len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            if d < best.d { best = (d, i, t) }
            i += 1
        }
        seg = best.i
        let (a, b) = (line[seg], line[seg + 1])
        let at = along[seg] + best.t * (along[seg + 1] - along[seg])
        let snapped = CLLocationCoordinate2D(latitude: a.latitude + best.t * (b.latitude - a.latitude),
                                             longitude: a.longitude + best.t * (b.longitude - a.longitude))
        // Upcoming maneuver: the first whose point lies ahead of the snap (the last one, `arrive`, at worst).
        let ms = route.maneuvers
        let step = ms.indices.first { along[min(ms[$0].geometry_index, along.count - 1)] > at + 1 } ?? ms.count - 1
        let toStep = along[min(ms[step].geometry_index, along.count - 1)] - at
        // Time: the current step's duration scaled by what is left of it, plus every later step.
        let cur = max(step - 1, 0)
        let stepLen = along[min(ms[step].geometry_index, along.count - 1)] - along[min(ms[cur].geometry_index, along.count - 1)]
        let toStep_s = stepLen > 0 ? ms[cur].duration_s * toStep / stepLen : 0
        let later = ms[step...].reduce(0) { $0 + $1.duration_s }
        return GuidanceProgress(snapped: snapped, bearing: Self.bearing(a, b), offset_m: best.d, step: step,
                                toStep_m: max(toStep, 0), toStep_s: toStep_s, remaining_m: along[along.count - 1] - at,
                                remaining_s: toStep_s + later)
    }

    static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        111_195 * hypot(a.latitude - b.latitude, (a.longitude - b.longitude) * cos(a.latitude * .pi / 180))
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let d = atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180), b.latitude - a.latitude) * 180 / .pi
        return (d + 360).truncatingRemainder(dividingBy: 360)
    }
}
