import Foundation
import LowbridgeEngine

// Road reports from drivers: police, crashes, hazards, closed roads and construction. The phone keeps its own, and with a report
// server (server/reports) shares them; the rules here and there are the same, keep the two in step. A report is never more
// than what a driver said: it is shown with its age and how many agree, it expires by itself, and nothing reroutes on it.

public enum ReportKind: String, Codable, CaseIterable, Sendable {
    case police, crash, hazard, closed, construction

    public var title: String {
        switch self {
        case .police: "Police"
        case .crash: "Crash"
        case .hazard: "Hazard"
        case .closed: "Road closed"
        case .construction: "Construction"
        }
    }

    /// Seconds it lives after the last driver who saw it.
    public var life_s: Double {
        switch self {
        case .police: 30 * 60
        case .crash, .hazard: 3600
        case .closed: 4 * 3600
        case .construction: 8 * 3600
        }
    }

    /// The kind in what a driver said, and whether they meant the other side of the road. nil when no kind was said.
    public static func heard(_ text: String) -> (kind: ReportKind, otherSide: Bool)? {
        let t = " " + text.lowercased().map { $0.isLetter ? String($0) : " " }.joined() + " "
        func has(_ words: [String]) -> Bool { words.contains { t.contains(" \($0) ") } }
        let kind: ReportKind
        if has(["police", "cop", "cops", "trooper", "officer", "speed trap"]) { kind = .police }
        else if has(["crash", "accident", "collision", "wreck"]) { kind = .crash }
        else if has(["closed", "closure", "blocked"]) { kind = .closed }
        else if has(["construction", "roadwork", "road work", "work zone"]) { kind = .construction }
        else if has(["hazard", "debris", "pothole", "animal", "object", "stalled"]) { kind = .hazard }
        else { return nil }
        return (kind, has(["other side", "opposite", "oncoming"]))
    }
}

public struct RoadReport: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: ReportKind
    public var lat: Double, lon: Double
    public var course: Double?  // degrees from north; nil when the GPS had none
    public var created: Date, seen: Date, expires: Date
    public var yes = 0, no = 0  // other drivers: still there, gone
    public var mine = false

    public var location: GeoPoint { GeoPoint(latitude: lat, longitude: lon) }
    /// Two drivers say it is gone, and fewer say it is there.
    public var gone: Bool { no >= 2 && no > yes }
    public func live(_ now: Date) -> Bool { expires > now && !gone }

    public init(id: String = UUID().uuidString, kind: ReportKind, at p: GeoPoint, course: Double?, now: Date, mine: Bool = false) {
        self.id = id; self.kind = kind; lat = p.latitude; lon = p.longitude; self.course = course
        created = now; seen = now; expires = now.addingTimeInterval(kind.life_s); self.mine = mine
    }

    /// Another driver's answer. "Yes" renews it, to three lifetimes in all at most.
    public mutating func answer(_ there: Bool, now: Date) {
        if !there { no += 1; return }
        yes += 1; seen = now
        expires = min(max(expires, now.addingTimeInterval(kind.life_s)), created.addingTimeInterval(3 * kind.life_s))
    }
}

public enum ReportRules {
    /// Reports of one kind this close, the same way, are one.
    public static let same_m = 150.0, sameCourse_deg = 60.0

    public static func same(_ a: RoadReport, _ b: RoadReport) -> Bool {
        a.kind == b.kind && RouteTracker.meters(a.location, b.location) <= same_m && Geo.sameWay(a.course, b.course, within: sameCourse_deg)
    }

    /// The server's reports with this phone's own: what the server has wins, a report of ours not yet on it stays, and one of
    /// ours it has is marked as ours.
    public static func merged(server: [RoadReport], phone: [RoadReport], mine: Set<String>, now: Date) -> [RoadReport] {
        var out = server.map { r in var r = r; r.mine = mine.contains(r.id); return r }
        for p in phone where !out.contains(where: { $0.id == p.id || same($0, p) }) { out.append(p) }
        return out.filter { $0.live(now) }
    }
}

public enum ReportText {
    static func ago(_ date: Date, now: Date) -> String {
        let min = Int(max(now.timeIntervalSince(date), 0) / 60)
        if min < 1 { return "just now" }
        return min < 90 ? "\(min) min ago" : "\(min / 60) hours ago"
    }

    /// "Reported 4 min ago · not confirmed", "3 drivers · 2 min ago", "Your report · 4 min ago".
    public static func status(_ r: RoadReport, now: Date) -> String {
        var s: String
        if r.yes > 0 { s = "\(r.yes + 1) drivers · \(ago(r.seen, now: now))" }
        else if r.mine { s = "Your report · \(ago(r.created, now: now))" }
        else { s = "Reported \(ago(r.created, now: now)) · not confirmed" }
        if r.no > 0 { s += r.no == 1 ? " · 1 says gone" : " · \(r.no) say gone" }
        return s
    }

    /// The short line of the driving row.
    public static func short(_ r: RoadReport) -> String { r.yes > 0 ? "\(r.yes + 1) drivers" : r.mine ? "yours" : "not confirmed" }
    /// What the voice adds after the distance.
    public static func sureness(_ r: RoadReport) -> String { r.yes > 0 ? "\(r.yes + 1) drivers say so" : r.mine ? "your report" : "not confirmed" }

    public static func spoken(_ k: ReportKind) -> String {
        switch k {
        case .police: "Police reported"
        case .crash: "Crash reported"
        case .hazard: "Hazard reported"
        case .closed: "Road closure reported"
        case .construction: "Construction reported"
        }
    }

    public static func question(_ k: ReportKind) -> String {
        "\(spoken(k)) back there. Still there? Say yes or no."
    }

    /// The answer in what was heard. nil for anything else, and for silence: no answer is not an answer.
    public static func answer(_ text: String) -> Bool? {
        let t = " " + text.lowercased().map { $0.isLetter ? String($0) : " " }.joined() + " "
        func has(_ words: [String]) -> Bool { words.contains { t.contains(" \($0) ") } }
        let no = has(["no", "nope", "gone", "not there", "nothing"]), yes = has(["yes", "yeah", "yep", "yup", "still there"])
        if no { return false }
        return yes ? true : nil
    }
}

/// When to ask "Still there?": once per report, only just after passing it, never close to a turn or over anything else, and at
/// most once every few minutes.
public struct StillThere {
    public static let between_s = 300.0, quietBeforeTurn_s = 15.0, passed_m = 60.0, tooFar_m = 500.0
    private var asked: Set<String> = []
    private var last: Date?
    private var near: [String: Double] = [:]  // the closest the car has been

    public init() {}

    /// Once per fix. `quiet`: nothing is being said, no turn, lane change or warning is near. Returns the report to ask about.
    public mutating func due(_ reports: [RoadReport], here: GeoPoint, course: Double?, quiet: Bool, now: Date) -> RoadReport? {
        var pick: RoadReport?
        for r in reports where !r.mine && !asked.contains(r.id) && r.live(now) {
            let d = RouteTracker.meters(here, r.location)
            let closest = min(near[r.id] ?? .infinity, d)
            near[r.id] = closest
            // Driven by it (close, the same way) and now pulling away.
            guard closest <= 80, d >= closest + Self.passed_m, d <= Self.tooFar_m, Geo.sameWay(r.course, course, within: ReportRules.sameCourse_deg) else { continue }
            pick = pick ?? r
        }
        guard let r = pick, quiet, last.map({ now.timeIntervalSince($0) >= Self.between_s }) ?? true else { return nil }
        asked.insert(r.id); last = now
        return r
    }
}

/// The map squares reports are read by (0.1 degree, as the server's).
public enum ReportTiles {
    public static let max = 25
    public static func key(_ lat: Double, _ lon: Double) -> String { "\(Int((lat * 10).rounded(.down))):\(Int((lon * 10).rounded(.down)))" }

    /// The car's square and the eight around it, then the squares along the next `reach_m` of the route.
    public static func wanted(here: GeoPoint, ahead line: [GeoPoint] = [], reach_m: Double = 40_000) -> [String] {
        var out: [String] = []
        func add(_ lat: Double, _ lon: Double) {
            let k = key(lat, lon)
            if out.count < max && !out.contains(k) { out.append(k) }
        }
        for dy in [0.0, -0.1, 0.1] { for dx in [0.0, -0.1, 0.1] { add(here.latitude + dy, here.longitude + dx) } }
        var d = 0.0
        for i in line.indices.dropFirst() {
            d += RouteTracker.meters(line[i - 1], line[i])
            if d > reach_m { break }
            add(line[i].latitude, line[i].longitude)
        }
        return out
    }
}

/// What the report server answers (server/reports): ages in seconds, so the two clocks need not agree.
public struct ReportWire: Decodable {
    public struct Item: Decodable {
        public var id: String, kind: String, lat: Double, lon: Double, course: Double?
        public var age_s: Double, seen_s: Double, left_s: Double, yes: Int, no: Int

        /// nil for a kind this version does not know.
        public func report(now: Date) -> RoadReport? {
            guard let k = ReportKind(rawValue: kind) else { return nil }
            var r = RoadReport(id: id, kind: k, at: GeoPoint(latitude: lat, longitude: lon), course: course, now: now.addingTimeInterval(-age_s))
            r.seen = now.addingTimeInterval(-seen_s); r.expires = now.addingTimeInterval(left_s); r.yes = yes; r.no = no
            return r
        }
    }
    public var reports: [Item]?
    public var report: Item?
    public var undo: String?
}
