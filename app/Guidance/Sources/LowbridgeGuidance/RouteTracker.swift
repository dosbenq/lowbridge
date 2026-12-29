import Foundation
import LowbridgeEngine

/// A latitude/longitude pair; no CoreLocation, so the package builds everywhere.
public struct GeoPoint: Equatable, Sendable {
    public var latitude: Double, longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }
}

/// Where the car is on the route after one GPS fix.
public struct GuidanceProgress: Equatable {
    public var snappedPoint: GeoPoint  // the fix moved onto the route line
    public var bearing: Double         // route direction there, degrees from north
    public var offset_m: Double        // raw fix to the line
    public var step: Int               // index of the upcoming maneuver
    public var toStep_m: Double, toStep_s: Double
    public var remaining_m: Double, remaining_s: Double
    public var along_m = 0.0              // along the line from its start to the snap
    /// Near the end along the route and near it across: a car on a road beside the destination snaps to the end too.
    public var arrived: Bool { toStep_m < 20 && remaining_m < 20 && offset_m < 40 }
    public var stopArrival: Int?       // 1-based stop (of the whole trip, LB-105) whose arrival maneuver is within 20 m (LB-051)
    /// Set when the car is not on the route line (a car park, a private drive, another road): where the driver is shown, and which way.
    public var awayPoint: GeoPoint?, awayBearing: Double?
    /// What the map draws. `snappedPoint` stays on the route: progress, prompts and lanes are measured from it.
    public var shownPoint: GeoPoint { awayPoint ?? snappedPoint }
    public var shownBearing: Double { awayBearing ?? bearing }
    public static func == (a: Self, b: Self) -> Bool {
        a.snappedPoint == b.snappedPoint && a.step == b.step && a.offset_m == b.offset_m && a.awayPoint == b.awayPoint && a.awayBearing == b.awayBearing
    }
}

/// Snaps fixes to a route line and finds the upcoming maneuver. The search runs forward from the last snap
/// (a window of about 600 m), so a fix never jumps to a parallel or later stretch of the same route.
public struct RouteTracker {
    public let route: Route
    public let line: [GeoPoint]
    private let along: [Double]  // distance along the line to each vertex, m
    private var seg = 0          // segment (line[seg] to line[seg + 1]) of the last snap
    private var lastAt = 0.0, lastT = 0.0  // distance along the line of the last snap, and the fraction of its segment
    private var course: Double?  // the last known direction of travel, kept while stopped
    static let window_m = 600.0, nearAhead_m = 150.0, nearAccept_m = 40.0, tie_m = 0.1, jitter_m = 15.0, turnReach_m = 50.0
    // Stops. A leg that leaves a stop can run back along the leg into it (a dead end, a side street), so nothing past the next stop is
    // searched until the car has reached it. `visit_m`: near enough that driving away again counts the stop as made.
    static let visit_m = 30.0, reach_m = 5.0, leaveBack_m = 8.0, leaveSide_m = 8.0, onLine_m = 12.0
    private let stops: [Int]     // `arrive_waypoint` maneuvers, in order
    private var nextStop = 0     // index into `stops` of the one still ahead
    private var passedStop = -1  // the last stop's maneuver behind the car: `step` never goes back to it
    private var reached = false  // the snap got to the next stop: the legs after it may be searched
    private var closest_m = Double.infinity  // raw fix to the next stop's point, the least seen while near it and on the way in

    public init(route: Route, line: [GeoPoint]) {
        self.route = route
        self.line = line
        var d = [0.0]
        for i in line.indices.dropFirst() { d.append(d[i - 1] + Self.meters(line[i - 1], line[i])) }
        along = d
        stops = route.maneuvers.indices.filter { route.maneuvers[$0].type == "arrive_waypoint" }
    }

    private func vertex_m(_ i: Int) -> Double { along[min(route.maneuvers[i].geometry_index, along.count - 1)] }

    /// NAV-14 (US-28): puts the search at the segment nearest `fix` anywhere on the line, for a trip resumed mid-route (a new
    /// tracker starts at the route's beginning and only looks 600 m ahead). Not for use while driving: that is what the window is for.
    public mutating func seek(near fix: GeoPoint, after stopsMade: Int = 0) {
        guard line.count > 1 else { return }
        let k = cos(fix.latitude * .pi / 180) * 111_195
        var best = (d: Double.infinity, i: 0)
        // With stops already made, the leg into the last of them is behind, even where the way back runs along it.
        let first = stopsMade > 0 && stopsMade <= stops.count ? min(route.maneuvers[stops[stopsMade - 1]].geometry_index, line.count - 2) : 0
        for i in first..<(line.count - 1) {
            let ax = (line[i].longitude - fix.longitude) * k, ay = (line[i].latitude - fix.latitude) * 111_195
            let bx = (line[i + 1].longitude - fix.longitude) * k, by = (line[i + 1].latitude - fix.latitude) * 111_195
            let dx = bx - ax, dy = by - ay, len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            if d < best.d { best = (d, i) }
        }
        seg = best.i
        nextStop = max(stops.prefix { vertex_m($0) <= along[seg] }.count, min(stopsMade, stops.count))  // stops behind the car are made
        passedStop = nextStop > 0 ? stops[nextStop - 1] : -1
        reached = false; closest_m = .infinity
    }

    /// `course_deg`: the direction the car is moving, when it is known. It tells the two legs of a U-turn apart.
    public mutating func update(_ fix: GeoPoint, course_deg: Double? = nil) -> GuidanceProgress? {
        guard line.count > 1, !route.maneuvers.isEmpty else { return nil }
        if let c = course_deg, c >= 0 { course = c }
        let k = cos(fix.latitude * .pi / 180) * 111_195
        func xy(_ c: GeoPoint) -> (Double, Double) { ((c.longitude - fix.longitude) * k, (c.latitude - fix.latitude) * 111_195) }
        // Search forward in two tiers. Where the route crosses or doubles back on itself (an exit ramp that loops over the
        // mainline), a segment hundreds of metres ahead can lie nearer the fix than the road the car is on, and snapping
        // there skips the car ahead onto the ramp. So the segments within `nearAhead_m` of the last snap win whenever one
        // of them is within `nearAccept_m` (the off-route threshold); only a fix farther than that from all of them,
        // which is off the route there anyway, looks on to the full window.
        func nearest(_ limit: Double, before cap: Double) -> (d: Double, i: Int, t: Double) {
            var best = (d: Double.infinity, i: seg, t: 0.0), bestAhead = false
            var i = max(seg - 2, 0)
            while i < line.count - 1 && (i <= seg + 1 || along[i] - along[seg] < limit) && (i <= seg || along[i] < cap) {
                let (ax, ay) = xy(line[i]), (bx, by) = xy(line[i + 1])
                let (dx, dy) = (bx - ax, by - ay), len2 = dx * dx + dy * dy
                let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
                let d = hypot(ax + t * dx, ay + t * dy)
                // Where the route doubles back on the same street (a U-turn) both legs are equally near. The one that runs the
                // way the car is moving wins; with no course, the later one (NAV-6: where the car is after the turn), but
                // only when it is close enough along the route to have been driven to: a route can start toward a U-turn.
                let ahead = len2 > 0 && course.map { c in
                    let a = abs(atan2(dx, dy) * 180 / .pi - c).truncatingRemainder(dividingBy: 360)
                    return min(a, 360 - a) <= 90
                } ?? false
                let later = i > best.i && (course != nil || lastAt > Self.turnReach_m || along[i] + t * (along[i + 1] - along[i]) - lastAt <= Self.turnReach_m)
                if d < best.d - Self.tie_m || (d <= best.d + Self.tie_m && (ahead == bestAhead ? later : ahead)) { (best, bestAhead) = ((d, i, t), ahead) }
                i += 1
            }
            return best
        }
        func search(before cap: Double) -> (d: Double, i: Int, t: Double) {
            let near = nearest(Self.nearAhead_m, before: cap)
            return near.d > Self.nearAccept_m ? nearest(Self.window_m, before: cap) : near
        }
        func distance(_ s: (d: Double, i: Int, t: Double)) -> Double { along[s.i] + s.t * (along[s.i + 1] - along[s.i]) }
        let ms = route.maneuvers
        let stop = nextStop < stops.count ? stops[nextStop] : nil
        var best = search(before: stop.map { reached ? .infinity : vertex_m($0) } ?? .infinity)
        if let m = stop {
            let end = vertex_m(m), at = distance(best)
            var left = false  // came near the stop and drove away: turned round short of it, or into the car park beside it
            if closest_m.isFinite || (end - at <= Self.visit_m && (m == 0 || vertex_m(m - 1) <= at + 1)) {  // no turn still to make before it
                let d = Self.meters(fix, line[min(ms[m].geometry_index, line.count - 1)])
                // Only a car that was on the road in can have left it: one passing on a road beside the stop never was.
                left = closest_m.isFinite && (d >= closest_m + Self.leaveBack_m || best.d > Self.leaveSide_m)
                if best.d <= Self.onLine_m { closest_m = min(closest_m, d) }
            }
            if !reached && (left || at >= end - 0.5) { reached = true; best = search(before: .infinity) }  // at or past it: this fix already
            else if at >= end - Self.reach_m { reached = true }
            if left || distance(best) > end + 1 { passedStop = m; nextStop += 1; reached = false; closest_m = .infinity }
        }
        // NAV-6: GPS jitter must not step the car back over a maneuver it has just passed (found at U-turns and close junctions: one fix back, the next forward)
        if best.i < seg || (best.i == seg && best.t < lastT) {
            let back = lastAt - (along[best.i] + best.t * (along[best.i + 1] - along[best.i]))
            if back > 0 && back <= Self.jitter_m, best.d <= Self.nearAccept_m { best = (best.d, seg, lastT) }
        }
        seg = best.i; lastT = best.t
        let (a, b) = (line[seg], line[seg + 1])
        let at = along[seg] + best.t * (along[seg + 1] - along[seg])
        lastAt = at
        let snapped = GeoPoint(latitude: a.latitude + best.t * (b.latitude - a.latitude),
                               longitude: a.longitude + best.t * (b.longitude - a.longitude))
        // Upcoming maneuver: the first whose point lies ahead of the snap (the last one, `arrive`, at worst).
        let from = passedStop < 0 ? at : max(at, vertex_m(passedStop))  // the next leg's depart sits on the stop: passed too
        let step = ms.indices.first { $0 > passedStop && vertex_m($0) > from + 1 } ?? ms.count - 1
        let toStep = along[min(ms[step].geometry_index, along.count - 1)] - at
        // Time: the current step's duration scaled by what is left of it, plus every later step.
        let cur = max(step - 1, 0)
        let stepLen = along[min(ms[step].geometry_index, along.count - 1)] - along[min(ms[cur].geometry_index, along.count - 1)]
        let toStep_s = stepLen > 0 ? ms[cur].duration_s * toStep / stepLen : 0
        let later = ms[step...].reduce(0) { $0 + $1.duration_s }
        var p = GuidanceProgress(snappedPoint: snapped, bearing: Self.bearing(a, b), offset_m: best.d, step: step,
                                 toStep_m: max(toStep, 0), toStep_s: toStep_s, remaining_m: along[along.count - 1] - at,
                                 remaining_s: toStep_s + later)
        p.along_m = at
        if ms[step].type == "arrive_waypoint" && toStep < 20 { p.stopArrival = ms[step].waypoint_number ?? ms[...step].filter { $0.type == "arrive_waypoint" }.count }  // the engine's trip number (#121)
        return p
    }

    public static func meters(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        111_195 * hypot(a.latitude - b.latitude, (a.longitude - b.longitude) * cos(a.latitude * .pi / 180))
    }

    public static func bearing(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let d = atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180), b.latitude - a.latitude) * 180 / .pi
        return (d + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// Arrival short of the route's end: a car park entered before the route point, where `GuidanceProgress.arrived` never comes true.
/// Feed every fix; true after two in a row that are on the last leg, near its end, close to the pin, slow and off the route line.
/// A car still on the road (a queue, a red light) or driving past does not count.
public struct NearArrival: Equatable, Sendable {
    public static let remaining_m = 100.0, pin_m = 60.0, offLine_m = 15.0, slow_mps = 5.0
    private var streak = 0
    public init() {}

    /// `speed_mps` and `accuracy_m` are negative when unknown (or the position is only estimated): such a fix never counts.
    public mutating func latches(lastLeg: Bool, remaining_m: Double, offset_m: Double, pin_m: Double, speed_mps: Double, accuracy_m: Double) -> Bool {
        let near = lastLeg && remaining_m <= Self.remaining_m && pin_m <= Self.pin_m && offset_m >= Self.offLine_m
            && (0...Self.slow_mps).contains(speed_mps) && (0...ArrivalLatch.good_m).contains(accuracy_m)
        streak = near ? streak + 1 : 0
        return streak >= 2
    }
    public mutating func reset() { streak = 0 }
}

/// Whether a confirmed deviation is worth a new route. A route can only start on a road the graph has, so in a car park or on
/// a private drive (not in the data) a reroute starts somewhere else, the car is off that one too, and it asks again and again.
/// There the route is kept until the car is on a road again. A long trip's graph leaves out side streets away from the route,
/// so "no road here" is believed only while the car is slow and still near the route.
public enum RerouteGate {
    public static let slow_mps = 9.0, near_m = 200.0
    /// `speed_mps` is nil or negative when unknown.
    public static func allows(roadNearby: Bool, offset_m: Double, speed_mps: Double?) -> Bool {
        roadNearby || offset_m > near_m || (speed_mps ?? -1) >= slow_mps
    }
}

/// Reroute trigger: `fixes` fixes in a row more than `threshold_m` from the route line.
///
/// With movement info (LB-081) a fix only counts while the phone is moving, so GPS drift on a parked or very slow phone
/// cannot reroute it over and over. Moving means a known speed of at least `minSpeed_mps`; when the speed is unknown
/// (CoreLocation reports a negative one) it means the fix is farther from the last on-route fix than `minDisplacement_m`
/// and twice its horizontal accuracy. Before any on-route fix (and no `anchor`), a start far from the road is not gated.
public struct OffRouteDetector {
    public var threshold_m = 40.0, fixes = 2
    public var minSpeed_mps = 2.0, minDisplacement_m = 100.0
    private var count = 0
    private var anchor: GeoPoint?  // the last fix on the route, or where the last reroute started
    public init() {}
    /// Feed each fix's offset; true when it is time to reroute. Movement is not considered.
    public mutating func record(offset_m: Double) -> Bool {
        count = offset_m > threshold_m ? count + 1 : 0
        return count >= fixes
    }
    /// As `record(offset_m:)`, but a fix off the route counts only when the phone is moving (see above).
    /// `speed_mps` and `accuracy_m` are nil or negative when unknown.
    public mutating func record(offset_m: Double, at fix: GeoPoint, speed_mps: Double?, accuracy_m: Double?) -> Bool {
        if offset_m <= threshold_m { anchor = fix; return record(offset_m: offset_m) }
        let moving: Bool
        if let v = speed_mps, v >= 0 { moving = v >= minSpeed_mps }
        else if let a = anchor { moving = RouteTracker.meters(a, fix) > max(minDisplacement_m, 2 * max(accuracy_m ?? 0, 0)) }
        else { moving = true }
        if !moving && anchor != nil { count = 0; return false }
        return record(offset_m: offset_m)
    }
    /// Clears the count; `anchor` is where the car is after a reroute, so drift from there is judged by movement too.
    public mutating func reset(anchor: GeoPoint? = nil) { count = 0; self.anchor = anchor }
}
