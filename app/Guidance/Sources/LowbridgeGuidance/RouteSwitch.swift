import Foundation

/// NAV-1b: a long trip can be driven on its first stretch while the rest is planned. When the whole route is there, it must not take over just before the two
/// part: the driver would hear of a turn with no time to make it.
public enum RouteSwitch {
    /// The routes have to stay together for this far or this long from the car, whichever is longer.
    public static let least_m = 300.0, least_s = 25.0
    public static func needed(speed_mps: Double) -> Double { max(least_m, least_s * max(0, speed_mps)) }

    public enum Decision: Equatable {
        case now
        /// They part in this many metres: too close. Keep the early route and ask again.
        case wait(parts_m: Double)
        /// The car is not on the whole route, or going the other way: it needs another one, from where it is.
        case elsewhere
    }

    /// `early`: the line being driven; `along_m`: how far along it the car is, about; `car`: the car on it.
    public static func decide(early: [GeoPoint], whole: [GeoPoint], car: GeoPoint, along_m: Double, speed_mps: Double) -> Decision {
        let need = needed(speed_mps: speed_mps)
        guard let same = together(early, whole, car: car, along_m: along_m, upTo: need) else { return .elsewhere }
        return same >= need ? .now : .wait(parts_m: same)
    }

    /// Metres from the car along `early` for which `whole` is the same road in the same direction, `upTo` at most; also when `early` ends sooner. nil: not even at the car.
    static func together(_ early: [GeoPoint], _ whole: [GeoPoint], car: GeoPoint, along_m: Double, upTo: Double) -> Double? {
        let k = cos(car.latitude * .pi / 180) * 111_320.0
        func xy(_ p: GeoPoint) -> (x: Double, y: Double) { ((p.longitude - car.longitude) * k, (p.latitude - car.latitude) * 110_574) }
        // the car's place on `early`: the nearest segment not far from `along_m`, since a line can pass the same place twice
        var at = (seg: -1, t: 0.0, d: Double.infinity), s = 0.0
        for i in 0..<max(early.count - 1, 0) {
            let a = xy(early[i]), b = xy(early[i + 1]), n = hypot(b.x - a.x, b.y - a.y)
            defer { s += n }
            guard n > 0, s + n > along_m * 0.995 - 500, s < along_m * 1.005 + 500 else { continue }
            let t = min(max(-(a.x * (b.x - a.x) + a.y * (b.y - a.y)) / (n * n), 0), 1), d = hypot(a.x + t * (b.x - a.x), a.y + t * (b.y - a.y))
            if d < at.d { at = (i, t, d) }
        }
        guard at.seg >= 0 else { return nil }
        // the pieces of `whole` around the ground ahead
        let reach = upTo + 200
        var near: [(a: (x: Double, y: Double), b: (x: Double, y: Double))] = []
        for i in 0..<max(whole.count - 1, 0) {
            let a = xy(whole[i]), b = xy(whole[i + 1])
            if min(a.x, b.x) < reach, max(a.x, b.x) > -reach, min(a.y, b.y) < reach, max(a.y, b.y) > -reach, a != b { near.append((a, b)) }
        }
        func same(_ p: (x: Double, y: Double), _ dir: (x: Double, y: Double)) -> Bool {
            near.contains { q in
                let v = (x: q.b.x - q.a.x, y: q.b.y - q.a.y), n = hypot(v.x, v.y)
                guard v.x * dir.x + v.y * dir.y > 0.5 * n * hypot(dir.x, dir.y) else { return false }  // within 60 degrees
                let t = min(max(((p.x - q.a.x) * v.x + (p.y - q.a.y) * v.y) / (n * n), 0), 1)
                return hypot(q.a.x + t * v.x - p.x, q.a.y + t * v.y - p.y) < 12
            }
        }
        var done = 0.0, i = at.seg, first = true
        var from = { let a = xy(early[at.seg]), b = xy(early[at.seg + 1]); return (x: a.x + at.t * (b.x - a.x), y: a.y + at.t * (b.y - a.y)) }()
        while i < early.count - 1 {
            let to = xy(early[i + 1]), n = hypot(to.x - from.x, to.y - from.y)
            if n > 0.01 {
                let dir = (x: to.x - from.x, y: to.y - from.y), steps = max(1, Int((n / 15).rounded(.up)))
                for j in (first ? 0 : 1)...steps {
                    let f = Double(j) / Double(steps)
                    if !same((from.x + f * dir.x, from.y + f * dir.y), dir) { return first && j == 0 ? nil : done + max(0, f * n - n / Double(steps)) }
                    if done + f * n >= upTo { return upTo }
                }
                first = false
                done += n
            }
            from = to; i += 1
        }
        return upTo  // the early route ends on the whole one, which goes on
    }
}

/// How long to wait before the rest of the trip is planned again. With no connection that is soon and always the same; a trip that was refused is tried from
/// further along, where fewer roads are possible, with longer and longer waits.
public struct RestRetry: Equatable, Sendable {
    public enum Failure: Equatable, Sendable { case noConnection, refused }
    private var refusals = 0
    public init() {}
    public mutating func wait_s(after f: Failure) -> Double {
        guard f == .refused else { return 15 }
        refusals += 1
        return min(30 * pow(2, Double(refusals - 1)), 300)
    }
}
