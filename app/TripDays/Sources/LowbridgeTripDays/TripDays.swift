import Foundation

/// Why a route cannot be split (PL-5).
public enum TripDaysError: Error, Equatable {
    case tooFewPoints
    case invalidPoint(index: Int)
    case invalidValues(String)
    case invalidLimit
    case invalidMustStop(Int)
}

/// An ordered route to split. Polyline is `[lat, lon]` pairs, WGS84 (docs/interfaces/sketch.md).
/// Cumulative values have one entry per vertex, start at 0 and never decrease.
public struct DayRoute: Equatable {
    public let points: [[Double]]
    public let cumulativeDurationS: [Double]
    public let cumulativeDistanceM: [Double]
    /// Vertex indices where the user wants to stop (sorted, unique, strictly inside the route).
    public let mustStops: [Int]

    public init(points: [[Double]], cumulativeDurationS: [Double], cumulativeDistanceM: [Double],
                mustStops: [Int] = []) throws {
        try DayRoute.validatePoints(points)
        let n = points.count
        guard cumulativeDurationS.count == n, cumulativeDistanceM.count == n else {
            throw TripDaysError.invalidValues("need one cumulative value per point")
        }
        for arr in [cumulativeDurationS, cumulativeDistanceM] {
            guard arr.allSatisfy({ $0.isFinite && $0 >= 0 }), arr[0] == 0,
                  zip(arr, arr.dropFirst()).allSatisfy({ $0 <= $1 }) else {
                throw TripDaysError.invalidValues("cumulative values must start at 0 and not decrease")
            }
        }
        for m in mustStops where m < 0 || m >= n { throw TripDaysError.invalidMustStop(m) }
        self.points = points
        self.cumulativeDurationS = cumulativeDurationS
        self.cumulativeDistanceM = cumulativeDistanceM
        self.mustStops = Array(Set(mustStops)).sorted()
    }

    /// Per-segment values (`points.count - 1` each).
    public init(points: [[Double]], segmentDurationsS: [Double], segmentDistancesM: [Double],
                mustStops: [Int] = []) throws {
        try DayRoute.validatePoints(points)
        guard segmentDurationsS.count == points.count - 1, segmentDistancesM.count == points.count - 1,
              (segmentDurationsS + segmentDistancesM).allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw TripDaysError.invalidValues("need one non-negative value per segment")
        }
        try self.init(points: points, cumulativeDurationS: DayRoute.cumulative(segmentDurationsS),
                      cumulativeDistanceM: DayRoute.cumulative(segmentDistancesM), mustStops: mustStops)
    }

    /// Constant-speed fallback: only the total duration is known. Distances come from the polyline
    /// (haversine); time is spread in proportion to distance.
    public init(points: [[Double]], totalDurationS: Double, mustStops: [Int] = []) throws {
        try DayRoute.validatePoints(points)
        guard totalDurationS.isFinite, totalDurationS >= 0 else { throw TripDaysError.invalidValues("bad total duration") }
        let seg = (1..<points.count).map { DayRoute.haversineM(points[$0 - 1], points[$0]) }
        let dist = DayRoute.cumulative(seg)
        let total = dist.last ?? 0
        let n = points.count
        let dur: [Double] = (0..<n).map { i in
            total > 0 ? totalDurationS * dist[i] / total : totalDurationS * Double(i) / Double(n - 1)
        }
        try self.init(points: points, cumulativeDurationS: dur, cumulativeDistanceM: dist, mustStops: mustStops)
    }

    /// Index of the vertex closest to a `[lat, lon]` position, for turning a user stop into a must-stop.
    public func nearestVertex(to p: [Double]) -> Int {
        var best = 0, bestD = Double.infinity
        for (i, q) in points.enumerated() {
            let d = DayRoute.haversineM(p, q)
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    static func validatePoints(_ pts: [[Double]]) throws {
        guard pts.count >= 2 else { throw TripDaysError.tooFewPoints }
        for (i, p) in pts.enumerated() {
            guard p.count == 2, p.allSatisfy({ $0.isFinite }), abs(p[0]) <= 90, abs(p[1]) <= 180 else {
                throw TripDaysError.invalidPoint(index: i)
            }
        }
    }

    static func cumulative(_ seg: [Double]) -> [Double] {
        var out = [0.0]
        for s in seg { out.append(out.last! + s) }
        return out
    }

    static func haversineM(_ a: [Double], _ b: [Double]) -> Double {
        let r = 6_371_008.8, d = Double.pi / 180
        let dLat = (b[0] - a[0]) * d, dLon = (b[1] - a[1]) * d
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a[0] * d) * cos(b[0] * d) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

public struct DaySplitOptions: Equatable {
    /// Maximum drive time per day, hours. Default 6.
    public var maxDriveHours: Double
    /// Override for individual days, keyed by 0-based day index.
    public var maxDriveHoursPerDay: [Int: Double]

    public init(maxDriveHours: Double = 6, maxDriveHoursPerDay: [Int: Double] = [:]) {
        self.maxDriveHours = maxDriveHours
        self.maxDriveHoursPerDay = maxDriveHoursPerDay
    }
}

public struct TripDay: Equatable {
    public let index: Int            // 0-based
    public let startIndex: Int       // polyline vertex
    public let endIndex: Int
    public let startPoint: [Double]
    public let endPoint: [Double]
    public let distanceM: Double
    public let durationS: Double
    public let points: [[Double]]    // polyline slice, startIndex...endIndex inclusive
    public let limitHours: Double    // the limit that applied to this day
    /// The day is longer than its limit because one segment alone is longer than the limit.
    public let overLimit: Bool
    /// The day ends at a user must-stop.
    public let endsAtMustStop: Bool
}

public enum DaySplitter {
    static let eps = 1e-6
    /// A must-stop within this last share of the day window is preferred as the day's end.
    public static let mustStopWindow = 0.25
    /// A last day shorter than this share of its limit is redistributed.
    public static let minLastDayShare = 0.25

    public static func split(_ route: DayRoute, options: DaySplitOptions = DaySplitOptions()) throws -> [TripDay] {
        guard options.maxDriveHours.isFinite, options.maxDriveHours > 0,
              options.maxDriveHoursPerDay.values.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw TripDaysError.invalidLimit }
        let t = route.cumulativeDurationS
        let limitS: (Int) -> Double = { (options.maxDriveHoursPerDay[$0] ?? options.maxDriveHours) * 3600 }

        var spans = greedy(t, route.mustStops, limitS, scale: 1)
        let n = spans.count
        if n >= 2, let last = spans.last, t[last.end] - t[last.start] < minLastDayShare * limitS(n - 1) - eps {
            // Tiny last day: keep the day count, shrink the effective limit to the smallest that still fits.
            var lo = 0.0, hi = 1.0
            for _ in 0..<50 {
                let mid = (lo + hi) / 2
                if greedy(t, route.mustStops, limitS, scale: mid).count <= n { hi = mid } else { lo = mid }
            }
            let balanced = greedy(t, route.mustStops, limitS, scale: hi)
            if balanced.count == n, let bl = balanced.last,
               t[bl.end] - t[bl.start] > t[last.end] - t[last.start] {
                spans = balanced
            }
        }

        return spans.enumerated().map { i, sp in
            let dur = t[sp.end] - t[sp.start]
            return TripDay(index: i, startIndex: sp.start, endIndex: sp.end,
                           startPoint: route.points[sp.start], endPoint: route.points[sp.end],
                           distanceM: route.cumulativeDistanceM[sp.end] - route.cumulativeDistanceM[sp.start],
                           durationS: dur, points: Array(route.points[sp.start...sp.end]),
                           limitHours: limitS(i) / 3600,
                           overLimit: dur > limitS(i) + eps,
                           endsAtMustStop: route.mustStops.contains(sp.end))
        }
    }

    struct Span { var start: Int; var end: Int }

    /// Greedy fill: each day goes as far as `scale * limit` allows, then backs up to a must-stop in its last quarter.
    static func greedy(_ t: [Double], _ stops: [Int], _ limitS: (Int) -> Double, scale: Double) -> [Span] {
        let last = t.count - 1
        var spans: [Span] = []
        var s = 0
        while s < last {
            let lim = limitS(spans.count) * scale
            var e = s + 1                                   // a day always covers at least one segment
            while e < last, t[e + 1] - t[s] <= lim + eps { e += 1 }
            if t[e] - t[s] > lim + eps { /* single segment longer than the limit: kept whole */ }
            else if e < last {
                if let m = stops.last(where: { $0 > s && $0 <= e && t[$0] - t[s] >= (1 - mustStopWindow) * lim - eps }) { e = m }
            }
            spans.append(Span(start: s, end: e))
            s = e
        }
        return spans
    }
}
