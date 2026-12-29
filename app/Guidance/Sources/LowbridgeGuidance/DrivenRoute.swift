/// How much of the route is behind the car, for the map to draw grey.
public struct DrivenRoute: Equatable, Sendable {
    /// A fix farther than this from the line does not move the mark: the car may not be on the route there.
    public static let onRoute_m = 45.0
    private var routeID: Int?, along_m = 0.0

    public init() {}

    /// Every new progress. A new `routeID` is a new line, driven from its start.
    public mutating func note(routeID: Int, along_m: Double, offset_m: Double) {
        if self.routeID != routeID { self.routeID = routeID; self.along_m = 0 }
        if offset_m <= Self.onRoute_m { self.along_m = along_m }
    }

    /// Metres of line behind the car on route `routeID`, in whole steps so the map is not drawn again on every fix.
    /// The steps are longer on a very long line, where drawing it costs more; `points` is its vertex count.
    public func drawn(routeID: Int, points: Int) -> Double {
        guard self.routeID == routeID else { return 0 }
        let step = points > 8000 ? 40.0 : 10.0
        return (along_m / step).rounded(.down) * step
    }

    /// The first `metres` of a line: what was driven of a route that is being replaced, kept on the map. Empty when nothing was.
    public static func prefix(_ line: [GeoPoint], metres: Double) -> [GeoPoint] {
        guard metres > 0, line.count > 1 else { return [] }
        var out = [line[0]], left = metres
        for (a, b) in zip(line, line.dropFirst()) {
            let d = RouteTracker.meters(a, b)
            if d >= left {
                let t = d > 0 ? left / d : 0
                out.append(GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t))
                return out
            }
            out.append(b); left -= d
        }
        return out
    }

    /// The parts of the line to draw (shares of its length), divided at `share`: what is behind the car and what is ahead.
    public static func split(_ parts: [ClosedRange<Double>], at share: Double) -> (done: [ClosedRange<Double>], ahead: [ClosedRange<Double>]) {
        (parts.compactMap { $0.lowerBound < share ? $0.lowerBound...min($0.upperBound, share) : nil },
         parts.compactMap { $0.upperBound > share ? max($0.lowerBound, share)...$0.upperBound : nil })
    }
}
