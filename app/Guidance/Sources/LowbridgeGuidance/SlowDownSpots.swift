import Foundation
import LowbridgeEngine

// Where to slow down: speed cameras, drops in the posted limit, and police that drivers reported (RoadReports.swift). A report
// is always worded as a report, with its age and how many drivers said so: never as something the app knows. Pure values.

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

    /// Where the route passes each report heading the way it was made.
    public static func reports(_ reports: [RoadReport], line: [GeoPoint]) -> [RoadWarning] {
        reports.compactMap { r in
            var best = onRoute_m, at: Double?, d = 0.0
            for i in line.indices.dropFirst() {
                let a = line[i - 1], b = line[i], len = RouteTracker.meters(a, b)
                defer { d += len }
                guard len > 0, Geo.sameWay(r.course, Geo.bearing(a, b), within: ReportRules.sameCourse_deg) else { continue }
                let n = Geo.nearest(r.location, a, b)
                if n.off <= best { best = n.off; at = d + n.t * len }
            }
            return at.map { warning(r, at_m: $0) }
        }
    }

    /// Free drive has no route: a report counts when it is nearly dead ahead, close to the line the car is on, and was made
    /// heading this way.
    public static func reports(_ reports: [RoadReport], from here: GeoPoint, course: Double) -> [RoadWarning] {
        reports.compactMap { r in
            let d = RouteTracker.meters(here, r.location), off = Geo.turn(course, Geo.bearing(here, r.location))
            guard d <= 1200, off <= 25, d * sin(off * .pi / 180) <= 30, Geo.sameWay(r.course, course, within: ReportRules.sameCourse_deg) else { return nil }
            return warning(r, at_m: d)
        }
    }

    static func warning(_ r: RoadReport, at_m: Double) -> RoadWarning {
        var w = RoadWarning(kind: r.kind == .police ? .policeSeen : .roadReport, at_m: at_m, location: r.location)
        w.report = r; w.detail = r.kind.title; w.key = "report:" + r.id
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
            title = "Police reported"
            note = w.report.map { ReportText.status($0, now: now) }
        }
        let run = RoadWarnings.lookahead_m(speed_mps: roadSpeed_mps, kind: w.kind)
        return SlowDownCardText(title: title, line: line, note: note, over: over, progress: min(max(1 - distance_m / run, 0), 1))
    }
}
