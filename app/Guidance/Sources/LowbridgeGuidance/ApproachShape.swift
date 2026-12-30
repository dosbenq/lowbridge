import Foundation

/// The last stretch of road before a place, turned so that you arrive going up the page (interface-next, the place page).
public struct Approach: Equatable, Sendable {
    /// Metres from where the route ends: `right` of the direction of travel, `ahead` of it (negative: still to come).
    public struct Point: Equatable, Sendable {
        public var right, ahead: Double
    }
    public var road: [Point]
    /// The same rule the drive uses (`ArrivalSide`), so the drawing and the arrival card never disagree. Nil: not known.
    public var side: StreetSide?

    /// Routes shorter than this have no approach worth drawing.
    static let shortest_m = 30.0

    /// `route`: the route's line, last point last. `length_m`: how much of its end to draw.
    public static func of(route: [GeoPoint], destination: GeoPoint, length_m: Double = 110) -> Approach? {
        guard let end = route.last, let reading = ArrivalSide.side(route: route, destination: destination) else { return nil }
        var line = [end], left = length_m
        for p in route.dropLast().reversed() {
            let step = RouteTracker.meters(p, line[line.count - 1])
            if step >= left {  // cut the last piece where the stretch ends
                let a = line[line.count - 1], f = step > 0 ? left / step : 0
                line.append(GeoPoint(latitude: a.latitude + (p.latitude - a.latitude) * f, longitude: a.longitude + (p.longitude - a.longitude) * f))
                left = 0
                break
            }
            line.append(p)
            left -= step
        }
        guard length_m - left >= shortest_m else { return nil }
        line.reverse()
        // the direction of travel over the last `ArrivalSide.approach_m`
        var from = line[0]
        for p in line.dropLast().reversed() {
            from = p
            if RouteTracker.meters(p, end) >= ArrivalSide.approach_m { break }
        }
        let k = cos(end.latitude * .pi / 180) * 111_195
        let hx = (end.longitude - from.longitude) * k, hy = (end.latitude - from.latitude) * 111_195
        let length = hypot(hx, hy)
        guard length >= 1 else { return nil }
        let (ux, uy) = (hx / length, hy / length)
        let road = line.map { p in
            let x = (p.longitude - end.longitude) * k, y = (p.latitude - end.latitude) * 111_195
            return Point(right: x * uy - y * ux, ahead: x * ux + y * uy)
        }
        return Approach(road: road, side: reading.side)
    }
}
