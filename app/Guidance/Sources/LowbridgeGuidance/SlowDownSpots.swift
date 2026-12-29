import Foundation
import LowbridgeEngine

// Where to slow down: speed cameras, drops in the posted limit, and spots where the driver themselves saw police before.
// Lowbridge has no live police reports (no source it may use), so nothing here is ever a police car "ahead now": a saved
// spot is the driver's own memory of a place, and is worded as one. Pure values, so `swift test` covers it.

extension RoadWarning.Kind {
    /// A place to be at the limit by. These get the distance card with a progress bar and the "Slow to" call.
    public var isSlowDown: Bool { self == .speedCamera || self == .policeSeen || self == .speedDrop }
    /// A place someone may be measuring speed. It outranks signs and signals, and stays in view in the lane stage.
    public var isEnforcement: Bool { self == .speedCamera || self == .policeSeen }
    /// Still shown, as a short row, while a picture card or a lane move is up under the header.
    public var staysWithCards: Bool { isSlowDown || self == .railCrossing || self == .hazard }
    /// Frequent roadside signs that the map icons and the signal pill already show.
    var isMinorSign: Bool { self == .signals || self == .stop || self == .giveWay || self == .calming }
}

/// One tap of the police button: where the car was, which way it was heading, when.
public struct PoliceReport: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var lat: Double, lon: Double
    public var course: Double?  // degrees from north; nil when the GPS had none
    public var date: Date
    public var otherSide = false
}

/// Saved reports at one place, seen driving one way.
public struct PoliceSpot: Equatable {
    public var location: GeoPoint
    public var course: Double?
    public var times: Int
    public var last: Date
    public var otherSide: Bool

    public init(location: GeoPoint, course: Double?, times: Int, last: Date, otherSide: Bool) {
        self.location = location; self.course = course; self.times = times; self.last = last; self.otherSide = otherSide
    }
}

/// The driver's own reports. Kept on the phone only.
public struct PoliceReports: Codable, Equatable {
    public private(set) var all: [PoliceReport] = []
    public static let maxAge_s = 180.0 * 86400, max = 500
    /// Reports this close, the same way and the same side, are one spot.
    public static let sameSpot_m = 150.0, sameCourse_deg = 45.0
    /// A report is not played back on the drive it was made on.
    public static let quiet_s = 600.0

    public init() {}

    @discardableResult public mutating func add(at p: GeoPoint, course: Double?, now: Date) -> PoliceReport {
        let r = PoliceReport(lat: p.latitude, lon: p.longitude, course: course, date: now)
        all.removeAll { now.timeIntervalSince($0.date) > Self.maxAge_s }
        all.append(r)
        if all.count > Self.max { all.removeFirst(all.count - Self.max) }
        return r
    }

    public mutating func setOtherSide(_ id: UUID, _ other: Bool) {
        if let i = all.firstIndex(where: { $0.id == id }) { all[i].otherSide = other }
    }
    public mutating func remove(_ id: UUID) { all.removeAll { $0.id == id } }
    public mutating func clear() { all = [] }

    /// The places worth showing now, newest report first: old ones gone, the last ten minutes' left out.
    public func spots(now: Date) -> [PoliceSpot] {
        var out: [PoliceSpot] = []
        for r in all.sorted(by: { $0.date > $1.date }) {
            let age = now.timeIntervalSince(r.date)
            guard age >= Self.quiet_s, age <= Self.maxAge_s else { continue }
            let p = GeoPoint(latitude: r.lat, longitude: r.lon)
            if let i = out.firstIndex(where: {
                $0.otherSide == r.otherSide && RouteTracker.meters($0.location, p) <= Self.sameSpot_m && Geo.sameWay($0.course, r.course, within: Self.sameCourse_deg)
            }) {
                out[i].times += 1
            } else {
                out.append(PoliceSpot(location: p, course: r.course, times: 1, last: r.date, otherSide: r.otherSide))
            }
        }
        return out
    }

    public static func load(_ url: URL) -> PoliceReports {
        guard let d = try? Data(contentsOf: url), let r = try? JSONDecoder().decode(PoliceReports.self, from: d) else { return PoliceReports() }
        return r
    }
    public func save(_ url: URL) throws { try JSONEncoder().encode(self).write(to: url, options: .atomic) }
}

enum Geo {
    static func bearing(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let k = cos(a.latitude * .pi / 180)
        let d = atan2((b.longitude - a.longitude) * k, b.latitude - a.latitude) * 180 / .pi
        return d < 0 ? d + 360 : d
    }
    /// The nearest point of the segment a-b to `p`: how far off it is (m, on a flat patch) and where along the segment (0 to 1).
    static func nearest(_ p: GeoPoint, _ a: GeoPoint, _ b: GeoPoint) -> (off: Double, t: Double) {
        let m = 111_320.0, k = cos(a.latitude * .pi / 180) * m
        let bx = (b.longitude - a.longitude) * k, by = (b.latitude - a.latitude) * m
        let px = (p.longitude - a.longitude) * k, py = (p.latitude - a.latitude) * m
        let t = min(max((px * bx + py * by) / max(bx * bx + by * by, 1e-9), 0), 1)
        return (hypot(px - t * bx, py - t * by), t)
    }
    static func turn(_ a: Double, _ b: Double) -> Double { abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180) }
    /// An unknown heading matches either way: the spot is only "seen near here".
    static func sameWay(_ a: Double?, _ b: Double?, within: Double) -> Bool {
        guard let a, let b else { return true }
        return turn(a, b) <= within
    }
}

public enum SlowDown {
    /// A saved spot belongs to the route when the route passes this close to it, the same way.
    public static let onRoute_m = 40.0
    /// A drop in the posted limit worth an alert: at least this much (mph, km/h), over a stretch at least this long, with no
    /// more than this much road of unknown limit before it.
    public static let drop_mph = 10, drop_kmh = 20, dropLength_m = 100.0, dropGap_m = 150.0

    /// Where the route passes each saved spot heading the way it was seen.
    public static func police(_ spots: [PoliceSpot], line: [GeoPoint]) -> [RoadWarning] {
        spots.compactMap { s in
            var best = onRoute_m, at: Double?, d = 0.0
            for i in line.indices.dropFirst() {
                let a = line[i - 1], b = line[i], len = RouteTracker.meters(a, b)
                defer { d += len }
                guard len > 0, Geo.sameWay(s.course, Geo.bearing(a, b), within: PoliceReports.sameCourse_deg) else { continue }
                let n = Geo.nearest(s.location, a, b)
                if n.off <= best { best = n.off; at = d + n.t * len }
            }
            return at.map { warning(s, at_m: $0) }
        }
    }

    /// Free drive has no route: a spot counts when it is nearly dead ahead, close to the line the car is on, and was seen
    /// heading this way.
    public static func police(_ spots: [PoliceSpot], from here: GeoPoint, course: Double) -> [RoadWarning] {
        spots.compactMap { s in
            let d = RouteTracker.meters(here, s.location), off = Geo.turn(course, Geo.bearing(here, s.location))
            guard d <= 1200, off <= 25, d * sin(off * .pi / 180) <= 30, Geo.sameWay(s.course, course, within: PoliceReports.sameCourse_deg) else { return nil }
            return warning(s, at_m: d)
        }
    }

    static func warning(_ s: PoliceSpot, at_m: Double) -> RoadWarning {
        var w = RoadWarning(kind: .policeSeen, at_m: at_m, location: s.location)
        w.times = s.times; w.reportedAt = s.last; w.otherSide = s.otherSide
        return w
    }

    /// Where the posted limit falls, from the route's `speed_limits` (posted only: a gap means unknown, and nothing is assumed).
    public static func drops(_ limits: [SpeedLimit], line: [GeoPoint]) -> [RoadWarning] {
        var runs: [(from: Double, to: Double, value: Int, unit: String)] = []
        for l in limits {
            if let r = runs.last, r.value == l.value, r.unit == l.unit, l.from_m - r.to <= 30 { runs[runs.count - 1].to = l.to_m }
            else { runs.append((l.from_m, l.to_m, l.value, l.unit)) }
        }
        var out: [RoadWarning] = []
        for i in runs.indices.dropFirst() {
            let a = runs[i - 1], b = runs[i]
            guard a.unit == b.unit, b.from - a.to <= dropGap_m, a.value - b.value >= (b.unit == "mph" ? drop_mph : drop_kmh),
                  b.to - b.from >= dropLength_m else { continue }
            let p = RoadWarnings.point(along: b.from, line) ?? GeoPoint(latitude: 0, longitude: 0)
            var w = RoadWarning(kind: .speedDrop, at_m: b.from, location: p)
            w.limit = b.value; w.limitUnit = b.unit
            out.append(w)
        }
        return out
    }

    /// The posted limit at a distance along the route; nil where none is posted.
    static func limit(at m: Double, _ limits: [SpeedLimit]) -> (Int, String)? {
        limits.first { m >= $0.from_m - 1 && m < $0.to_m }.map { ($0.value, $0.unit) }
    }

    /// A camera's own `maxspeed` tag, only when it says its unit ("35 mph").
    static func taggedLimit(_ detail: String) -> (Int, String)? {
        let parts = detail.split(separator: " ")
        guard parts.count == 2, let v = Int(parts[0]), v > 0, parts[1] == "mph" || parts[1] == "km/h" else { return nil }
        return (v, String(parts[1]))
    }

    /// The car's speed in the limit's unit, when the GPS has one.
    public static func speed(_ mps: Double?, unit: String?) -> Int? {
        guard let mps, mps >= 0 else { return nil }
        return Int((mps * (unit == "km/h" ? 3.6 : 2.236936)).rounded())
    }

    /// Above the limit at the spot by more than the driver's margin. False when either is unknown.
    public static func over(_ w: RoadWarning, speed_mps: Double?, margin: Int) -> Bool {
        guard let limit = w.limit, let v = speed(speed_mps, unit: w.limitUnit) else { return false }
        return v > limit + Swift.max(margin, 0)
    }

    /// The stretch before the spot drawn amber on the map while the car is too fast for it.
    public static let brake_m = 150.0
    public static func zone(_ w: RoadWarning) -> ClosedRange<Double> { Swift.max(w.at_m - brake_m, 0)...Swift.max(w.at_m, 0) }
}

/// The words of the card for a slow-down spot.
public struct SlowDownCardText: Equatable {
    public var title: String
    public var line: String?   // "Limit 35 · you're at 44"
    public var note: String?   // a saved spot: that it is the driver's own memory, not a live report
    public var over: Bool
    /// How much of the run-up is behind the car, 0 to 1.
    public var progress: Double

    public static func make(_ w: RoadWarning, distance_m: Double, speed_mps: Double?, roadSpeed_mps: Double, margin: Int, now: Date) -> SlowDownCardText {
        let over = SlowDown.over(w, speed_mps: speed_mps, margin: margin)
        var line = w.limit.map { "Limit \($0)" }
        if over, let v = SlowDown.speed(speed_mps, unit: w.limitUnit) { line = (line.map { $0 + " · " } ?? "") + "you're at \(v)" }
        var title = "Speed camera", note: String?
        if w.kind == .speedDrop { title = "Limit drops to \(w.limit ?? 0)"; if !over { line = nil } }
        if w.kind == .policeSeen {
            title = "Police seen before"
            let when = w.reportedAt.map { ago($0, now: now) } ?? ""
            note = w.times > 1 ? "You, \(w.times) times, last \(when). Not live." : "You, \(when). Not live."
            if w.otherSide { note = "Other side of the road. " + (note ?? "") }
        }
        let run = RoadWarnings.lookahead_m(speed_mps: roadSpeed_mps, kind: w.kind)
        return SlowDownCardText(title: title, line: line, note: note, over: over, progress: min(max(1 - distance_m / run, 0), 1))
    }

    public static func ago(_ date: Date, now: Date) -> String {
        let days = Int(max(now.timeIntervalSince(date), 0) / 86400)
        switch days {
        case 0: return "in the last day"
        case 1: return "yesterday"
        case 2..<14: return "\(days) days ago"
        case 14..<60: return "\(days / 7) weeks ago"
        default: return "\(days / 30) months ago"
        }
    }
}
