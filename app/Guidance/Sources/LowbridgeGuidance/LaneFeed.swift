// Lane feed (LB-091, concept UI-4): the glue that runs `LaneEstimator` (LB-069) along a planned route. It turns what the
// route knows (lane moments LB-067, lane corridors LB-066, the maneuvers before them) into the estimator's evidence: when to
// start, anchors (an on-ramp merge or a right turn puts the car in the right lane), lane-count changes, the 150 m after the
// exit; and it takes each GPS fix and each lane change from `LaneChangeDetector` (LB-070). Pure Swift with no CoreLocation
// or CoreMotion, so the app, the simulator and the tests all drive the same code.
import Foundation
import LowbridgeEngine

/// Where on a route the lane estimator runs, and with what evidence. Built once per route; distances are along the route line.
public struct LaneProfile {
    public enum CountChange: Equatable { case added(LaneSide), ends(LaneSide) }
    public struct Anchor: Equatable { public var at_m: Double; public var side: LaneSide }
    public struct Change: Equatable { public var at_m: Double; public var change: CountChange }

    /// One lane moment (an exit or fork) and the approach the estimator follows for it.
    public struct Zone {
        public var maneuverIndex: Int
        public var from_m: Double          // the estimator starts here (the anchor, or where the lane count is first known)
        public var at_m: Double            // the maneuver
        public var end_m: Double           // the estimate is held until here (the lane stage ends 150 m after the maneuver)
        public var startCount: Int         // lanes at `from_m` (and until the first change)
        public var anchor: Anchor?         // an on-ramp merge or right turn on the way in
        public var changes: [Change]       // lanes starting and ending along the approach, in order
        public var targetLanes: [Int]      // lanes at the maneuver, 0 = leftmost
        public var laneCount: Int          // lanes at the maneuver (the moment's `lane_count`)

        /// Lanes on the road at `s`: `startCount` and the changes up to it.
        public func count(at s: Double) -> Int {
            changes.filter { $0.at_m <= s }.reduce(startCount) { n, c in
                if case .added = c.change { return n + 1 } else { return max(n - 1, 1) }
            }
        }
    }

    public private(set) var zones: [Zone] = []
    public let length_m: Double
    /// Lane starts and ends whose side could not be told (a middle lane), left out of the changes.
    public private(set) var ambiguousChanges = 0

    public static let anchorReach_m = 3000.0      // an anchor counts when it is within this of the maneuver (LB-069's evaluation)
    public static let holdAfter_m = LaneStagePlanner.after_m
    static let maxLateral_m = 12.0, tolerance_m = 12.0

    public init(route: Route) {
        let c = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var along = [0.0]
        for i in c.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(c[i - 1], c[i])) }
        length_m = along.last ?? 0
        guard c.count > 1 else { return }
        let ms = route.maneuvers
        func at(_ k: Int) -> Double { along[min(max(ms[k].geometry_index, 0), along.count - 1)] }
        for moment in route.lane_moments ?? [] where ms.indices.contains(moment.maneuver_index) {
            let k = moment.maneuver_index, here = at(k)
            let corridor = (route.lane_corridors ?? []).first { $0.maneuver_index == k && $0.kind != "turn" }
            // Lane intervals of the approach, from the corridor's centrelines: where each lane begins and ends along the route.
            var lanes: [(index: Int, from: Double, to: Double)] = []
            for l in corridor?.lanes ?? [] where l.branch == "approach" && l.centerline.count > 1 && l.index >= 0 {
                if let a = Self.project(l.centerline.first!, c, along), let b = Self.project(l.centerline.last!, c, along) {
                    lanes.append((l.index, min(a, b), max(a, b)))
                }
            }
            // The lane count is known from the corridor's start, else from `lanes_from_m` (or the 805 m window).
            let knownFrom = lanes.map(\.from).min() ?? here - (moment.lanes_from_m ?? moment.start_before_m)
            func active(_ s: Double, excluding i: Int? = nil) -> [Int] {
                lanes.indices.filter { $0 != i && lanes[$0].from - Self.tolerance_m <= s && s <= lanes[$0].to + Self.tolerance_m }.map { lanes[$0].index }
            }
            func side(_ index: Int, among others: [Int]) -> LaneSide? {
                guard let lo = others.min(), let hi = others.max() else { return nil }
                return index > hi ? .right : index < lo ? .left : nil
            }
            var changes: [Change] = []
            for (i, l) in lanes.enumerated() {
                if l.from > knownFrom + Self.tolerance_m, l.from < here - Self.tolerance_m {
                    if let s = side(l.index, among: active(l.from + 5, excluding: i)) { changes.append(.init(at_m: l.from, change: .added(s))) } else { ambiguousChanges += 1 }
                }
                if l.to < here - Self.tolerance_m, l.to > knownFrom {
                    if let s = side(l.index, among: active(l.to - 5, excluding: i)) { changes.append(.init(at_m: l.to, change: .ends(s))) } else { ambiguousChanges += 1 }
                }
            }
            changes.sort { $0.at_m < $1.at_m }
            // Anchor: the nearest on-ramp merge or right turn before the maneuver, with nothing else between (LB-069 anchors).
            // Always the right lane: the route does not say which side a merge joins from (its modifier is the turn's
            // geometry), so a merge that looks like it comes from the left is no anchor.
            var anchor: Anchor?
            for j in stride(from: k - 1, through: 0, by: -1) {
                if let a = Self.anchorPoint(ms, j, next: j + 1 < ms.count ? ms[j + 1] : nil, at: at) {
                    if a >= here - Self.anchorReach_m, a < here - 1 { anchor = Anchor(at_m: a, side: .right) }
                    break
                }
                if !["continue", "new name", "notification"].contains(ms[j].type) { break }
            }
            // An anchor before the lane count is known starts the estimator there, with the first known count.
            let from = max(min(anchor?.at_m ?? knownFrom, knownFrom), 0)
            zones.append(Zone(maneuverIndex: k, from_m: from, at_m: here, end_m: here + Self.holdAfter_m,
                              startCount: lanes.isEmpty ? moment.lane_count : max(active(knownFrom + 1).count, 1),
                              anchor: anchor, changes: changes, targetLanes: moment.target_lanes, laneCount: moment.lane_count))
        }
        zones.sort { $0.at_m < $1.at_m }
    }

    /// Where along the route a maneuver puts the car in the right lane: a merge (onto a freeway), the end of an on-ramp (its
    /// merge), a right turn. nil for anything else, and for a merge or ramp that bears left.
    static func anchorPoint(_ ms: [Maneuver], _ j: Int, next: Maneuver?, at: (Int) -> Double) -> Double? {
        let m = ms[j], left = (m.modifier ?? "").contains("left")
        switch m.type {
        case "merge": return left ? nil : at(j)
        case "on_ramp": return left || next == nil ? nil : at(j + 1)  // the ramp ends at the next maneuver
        case "turn", "end of road": return ["right", "sharp_right"].contains(m.modifier ?? "") ? at(j) + 20 : nil
        default: return nil
        }
    }

    /// Distance along the route of the point nearest to `p` ([lon, lat]), nil when it is more than 15 m from the line.
    static func project(_ p: [Double], _ line: [GeoPoint], _ along: [Double]) -> Double? {
        let k = cos(p[1] * .pi / 180) * 111_195
        var best = (d: Double.infinity, s: 0.0)
        for i in 0..<(line.count - 1) {
            let (ax, ay) = ((line[i].longitude - p[0]) * k, (line[i].latitude - p[1]) * 111_195)
            let (bx, by) = ((line[i + 1].longitude - p[0]) * k, (line[i + 1].latitude - p[1]) * 111_195)
            let (dx, dy) = (bx - ax, by - ay), l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max(-(ax * dx + ay * dy) / l2, 0), 1) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            if d < best.d { best = (d, along[i] + t * (along[i + 1] - along[i])) }
        }
        return best.d < 15 ? best.s : nil
    }

    /// Lanes on the road at `s` in the zone around it (nil outside every zone), for the simulated drive.
    public func zone(at s: Double) -> Zone? { zones.last { s >= $0.from_m && s <= $0.end_m } }

    public var isEmpty: Bool { zones.isEmpty }
}

/// Runs the estimator for one route, fix by fix. Publishes `estimate` (nil where nothing is known: no lane data, or between
/// stretches), which feeds `LaneStagePlanner.state(remaining_m:confidence:)`.
public struct LaneFeed {
    public let profile: LaneProfile
    public private(set) var estimate: LaneEstimate?
    /// Fixes handled and the seconds they took, for the CPU figures.
    public private(set) var cost = (fixes: 0, seconds: 0.0)

    private var estimator: LaneEstimator?
    private var zone: Int?              // index into profile.zones of the active zone
    private var nextChange = 0
    private var anchored = true
    private var crossed = false         // the maneuver is behind: the estimate is held until the zone ends
    private var last: (t: Double, s: Double)?
    private let params: LaneEstimator.Params

    /// `hasMotion` false (no gyroscope, or nothing samples it): lane changes cannot be seen, so the estimator is told that
    /// they go unnoticed (many missed changes a km) and stays unsure from the GPS offset alone, as it should (LB-069:
    /// GPS alone never reaches the 80% threshold) rather than claiming a lane it cannot follow.
    public init(route: Route, hasMotion: Bool = true, params: LaneEstimator.Params = .init()) {
        profile = LaneProfile(route: route)
        var p = params
        if !hasMotion { p.missedChangesPerKm = Self.blindMissedChangesPerKm }
        self.params = p
    }

    static let blindMissedChangesPerKm = 8.0

    /// True while motion is worth sampling: in a zone before its maneuver, or within 400 m (about 15 s on a freeway) of one
    /// starting, which leaves the detector its 2 s warm-up. `remaining_m` is `GuidanceProgress.remaining_m`.
    public func wantsMotion(remaining_m: Double) -> Bool {
        let s = profile.length_m - remaining_m
        return profile.zones.contains { s >= $0.from_m - 400 && s <= $0.at_m }
    }

    /// One GPS fix. `t` is seconds on any steady clock (the fix's own time), `raw` the reported position, `progress` the
    /// tracker's result for it.
    public mutating func fix(raw: GeoPoint, accuracy_m: Double, t: Double, progress p: GuidanceProgress) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { cost.fixes += 1; cost.seconds += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9 }
        let s = profile.length_m - p.remaining_m
        let dt = last.map { min(max(t - $0.t, 0), 10) } ?? 0, dist = last.map { min(max(s - $0.s, 0), 500) } ?? 0
        defer { last = (t, s) }
        if let z = zone, s < profile.zones[z].from_m - 50 || s > profile.zones[z].end_m { stop() }  // back (a new route piece) or past the end
        if zone == nil { start(s) }
        guard let zi = zone, !crossed, var e = estimator else { return }
        let z = profile.zones[zi]
        if let a = z.anchor, !anchored, s >= a.at_m {
            anchored = true
            e.anchor(lanes: [a.side == .right ? e.laneCount - 1 : 0], laneCount: e.laneCount)
        }
        while nextChange < z.changes.count, s >= z.changes[nextChange].at_m {
            switch z.changes[nextChange].change {
            case .added(let side): e.laneAdded(on: side)
            case .ends(let side): e.laneEnds(on: side)
            }
            nextChange += 1
        }
        e.advance(dt_s: dt, distance_m: dist)
        if s >= z.at_m {  // the maneuver: the stage holds what it had; the estimator now follows the branch (the lanes that feed it)
            estimate = e.estimate
            if e.laneCount == z.laneCount { e.keepOnly(lanes: z.targetLanes) }
            crossed = true; estimator = e; return
        }
        if p.offset_m <= LaneProfile.maxLateral_m, accuracy_m > 0 {
            e.gps(lateral_m: LaneEstimator.lateralOffset(fix: raw, snapped: p.snappedPoint, bearing: p.bearing), accuracy_m: accuracy_m)
        }
        estimator = e
        estimate = e.estimate
    }

    /// A lane change from the detector (LB-070), with the event's own confidence as the chance it is real. Ignored outside a zone.
    public mutating func laneChange(_ e: LaneChangeDetector.Event) {
        guard zone != nil, !crossed, var est = estimator else { return }
        for _ in 0..<max(e.lanes, 1) { est.laneChange(e.direction == .left ? .left : .right, precision: e.confidence) }
        estimator = est
        estimate = est.estimate
    }

    /// Back to nothing known (a new route, navigation ending).
    public mutating func reset() { stop(); last = nil }

    private mutating func start(_ s: Double) {
        guard let zi = profile.zones.firstIndex(where: { s >= $0.from_m && s < $0.at_m }) else { return }
        let z = profile.zones[zi]
        zone = zi; crossed = false
        estimator = LaneEstimator(laneCount: z.count(at: s), params: params)
        estimate = estimator?.estimate
        nextChange = z.changes.firstIndex { $0.at_m > s } ?? z.changes.count
        // An anchor behind a car that joined the zone late (a reroute onto the road) did not happen on this drive.
        anchored = z.anchor.map { $0.at_m < s && s - z.from_m > 100 } ?? true
    }

    private mutating func stop() { zone = nil; estimator = nil; estimate = nil; crossed = false; nextChange = 0; anchored = true }
}
