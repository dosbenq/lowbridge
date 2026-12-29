import Foundation
import LowbridgeEngine

/// When the car will be where on a route: the maneuvers' own distances and times, and the wait at each stop.
public struct RouteTimeline {
    let line: [GeoPoint]
    private let along: [Double]                   // metres to each point of `line`, scaled to the maneuvers' total
    private let marks: [(m: Double, s: Double)]   // distance and time from the start; two at one distance are a stop
    public let distance_m: Double, duration_s: Double

    /// The wait at each stop, the trip sheet's `dwellMin`.
    public static let dwell_s = 300.0

    public init(route r: Route) {
        let line = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var marks: [(m: Double, s: Double)] = [(0, 0)]
        var m = 0.0, s = 0.0
        for (i, x) in r.maneuvers.enumerated() {
            if x.type == "arrive_waypoint", i > 0 { s += Self.dwell_s; marks.append((m, s)) }
            guard x.distance_m > 0 || x.duration_s > 0 else { continue }
            m += x.distance_m; s += x.duration_s
            marks.append((m, s))
        }
        if m <= 0 { marks = [(0, 0), (r.distance_m, r.duration_s)]; m = r.distance_m; s = r.duration_s }
        var along = [0.0]
        for i in line.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(line[i - 1], line[i])) }
        let scale = (along.last ?? 0) > 0 ? m / along.last! : 1
        self.line = line; self.along = along.map { $0 * scale }; self.marks = marks
        distance_m = m; duration_s = s
    }

    /// Seconds from the start to `d` metres along; at a stop, the time of arrival there.
    public func time(at d: Double) -> Double {
        guard let i = marks.firstIndex(where: { $0.m >= d }) else { return duration_s }
        guard i > 0 else { return marks[0].s }
        let a = marks[i - 1], b = marks[i]
        return b.m > a.m ? a.s + (b.s - a.s) * (d - a.m) / (b.m - a.m) : b.s
    }

    /// The distance driven after `s` seconds.
    public func distance(at s: Double) -> Double {
        guard let i = marks.firstIndex(where: { $0.s >= s }) else { return distance_m }
        guard i > 0 else { return 0 }
        let a = marks[i - 1], b = marks[i]
        return b.s > a.s ? a.m + (b.m - a.m) * (s - a.s) / (b.s - a.s) : b.m
    }

    public func point(at d: Double) -> GeoPoint {
        guard line.count > 1 else { return line.first ?? GeoPoint(latitude: 0, longitude: 0) }
        var lo = 1, hi = along.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if along[mid] < d { lo = mid + 1 } else { hi = mid }
        }
        let a = line[lo - 1], b = line[lo], len = along[lo] - along[lo - 1]
        let t = len > 0 ? min(max((d - along[lo - 1]) / len, 0), 1) : 0
        return GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t)
    }

    /// The way the road runs from `d` over the next 100 m, degrees from north; nil at the very end.
    public func heading(at d: Double) -> Double? {
        let end = min(d + 100, distance_m), a = point(at: min(d, max(end - 100, 0))), b = point(at: end)
        return RouteTracker.meters(a, b) > 5 ? RouteTracker.bearing(a, b) : nil
    }
}
