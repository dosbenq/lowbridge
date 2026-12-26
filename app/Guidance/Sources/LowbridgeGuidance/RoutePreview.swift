import Foundation
import LowbridgeEngine

// The route screen of the Inlay design: where each route's time label sits on the map, and the one hard moment worth showing before
// Start. Pure functions of the routes.

public enum RouteLabel {
    /// The point of `line` ([lon, lat]) that is farthest from every one of `others`, so the label says which line it belongs to;
    /// the middle of the line when there are no others or it never leaves them. Looks at the middle three quarters only, so a label
    /// does not sit on the start or the end.
    public static func point(_ line: [[Double]], apartFrom others: [[[Double]]]) -> [Double]? {
        point(line, apartFrom: others, clearOf: [], metresPerPoint: 1, near: 0.5)
    }

    /// One label place for each line, in order, each kept clear of the ones before it so that the bubbles do not stack. The order is the
    /// routes' own, not the chosen one first, so a bubble stays put when another route is chosen.
    public static func points(_ lines: [[[Double]]]) -> [[Double]?] {
        let all = lines.flatMap { $0 }
        // The map shows all the routes at once, in roughly this many screen points between the search bar and the panel: that gives the
        // metres one point stands for, and so how far apart two bubbles have to be on the ground.
        var scale = 1.0
        if let first = all.first {
            var (w, s, e, n) = (first[0], first[1], first[0], first[1])
            for c in all { w = min(w, c[0]); e = max(e, c[0]); s = min(s, c[1]); n = max(n, c[1]) }
            scale = max(TurnLanes.meters([w, s], [e, s]) / fitted.width, TurnLanes.meters([w, s], [w, n]) / fitted.height, 1)
        }
        var placed: [[Double]] = []
        return lines.indices.map { i in
            // where the routes run together, each label has its own share of the line to start from, so they spread along it
            let p = point(lines[i], apartFrom: lines.indices.filter { $0 != i }.map { lines[$0] }, clearOf: placed, metresPerPoint: scale,
                          near: (Double(i) + 0.5) / Double(lines.count))
            if let p { placed.append(p) }
            return p
        }
    }

    static let fitted = (width: 310.0, height: 170.0)  // screen points the routes are fitted into, with warnings in the panel
    static let bubble = (width: 80.0, height: 40.0)    // screen points two bubbles need between them, across or down

    /// How clear `p` is of the nearest placed label: 1 or more when the two bubbles do not overlap.
    static func clearance(_ p: [Double], of placed: [[Double]], metresPerPoint: Double) -> Double {
        placed.map { q in
            max(TurnLanes.meters(p, [q[0], p[1]]) / (bubble.width * metresPerPoint), TurnLanes.meters(p, [p[0], q[1]]) / (bubble.height * metresPerPoint))
        }.min() ?? .infinity
    }

    private static func point(_ line: [[Double]], apartFrom others: [[[Double]]], clearOf placed: [[Double]], metresPerPoint: Double,
                              near share: Double) -> [Double]? {
        guard line.count > 1 else { return line.first }
        let samples = resample(line, from: 0.125, to: 0.875, count: 40)
        let thin = others.filter { $0.count > 1 }.map { resample($0, from: 0, to: 1, count: 200) }
        let middle = samples[Int((share * Double(samples.count - 1)).rounded())]  // the middle for a label on its own
        func free(_ p: [Double]) -> Bool { clearance(p, of: placed, metresPerPoint: metresPerPoint) >= 1 }
        var clear = samples.filter(free)
        if clear.isEmpty {  // no room in the middle: nearer the ends will do
            let wide = resample(line, from: 0.02, to: 0.98, count: 80)
            clear = wide.filter(free)
            // every place on this line would cover another bubble: the one that covers least
            if clear.isEmpty { return wide.max { clearance($0, of: placed, metresPerPoint: metresPerPoint) < clearance($1, of: placed, metresPerPoint: metresPerPoint) } }
        }
        let atMiddle = clear.min { TurnLanes.meters($0, middle) < TurnLanes.meters($1, middle) }!
        guard !thin.isEmpty else { return atMiddle }
        let far = clear.map { p in (p: p, d: thin.map { TurnLanes.distance(p, to: $0) }.min()!) }.max { $0.d < $1.d }!
        return far.d > 25 ? far.p : atMiddle
    }

    /// `count` + 1 points evenly along the part of the line between two shares of its length, in one pass over it.
    static func resample(_ line: [[Double]], from: Double, to: Double, count: Int) -> [[Double]] {
        var along = [0.0]
        for i in line.indices.dropFirst() { along.append(along[i - 1] + TurnLanes.meters(line[i - 1], line[i])) }
        let total = along[along.count - 1]
        var k = 1
        return (0...count).map { n in
            let m = total * (from + (to - from) * Double(n) / Double(count))
            while k < line.count - 1 && along[k] < m { k += 1 }
            let span = along[k] - along[k - 1], t = span > 0 ? min(max((m - along[k - 1]) / span, 0), 1) : 0, a = line[k - 1], b = line[k]
            return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
        }
    }
}

/// An exit or fork that comes soon after the move before it, from the route's lane moments: the thing to know before setting off.
public struct HardMoment: Equatable {
    public var exit: Bool             // else a fork
    public var exitNumber: String
    public var road: String           // the road it is on; "" unknown
    public var after_m: Double        // from the move before it
    public var prior: String          // that move's maneuver type: "merge", "off_ramp", …
    public var afterMerge: Bool { prior == "merge" }
    public var lanes: String          // "right lane", "two left lanes"
    public var side: String           // "left", "right" or "middle"

    public static let soon_m = 850.0  // what still reads as "0.5 mi"

    /// The first one on the route; nil when the lane data shows none.
    public static func first(route: Route) -> HardMoment? {
        let ms = route.maneuvers
        for moment in route.lane_moments ?? [] {
            let k = moment.maneuver_index
            guard k > 0, ms.indices.contains(k), ms[k].distance_before_m <= soon_m, ["merge", "on_ramp", "off_ramp", "fork", "keep", "turn"].contains(ms[k - 1].type),
                  let lanes = moment.phrase.components(separatedBy: " from ").first, !lanes.isEmpty else { continue }
            return HardMoment(exit: moment.kind == "exit", exitNumber: moment.exit_ref, road: ms[k - 1].road, after_m: ms[k].distance_before_m,
                              prior: ms[k - 1].type, lanes: lanes, side: moment.side)
        }
        return nil
    }

    public var title: String {
        let what = exit ? "exit" : "fork"
        return road.isEmpty ? "A quick \(what)" : "A quick \(what) on \(road)"
    }

    /// `distance`: `after_m` as the app shows distances.
    public func text(distance: String) -> String {
        let what = exit ? (exitNumber.isEmpty ? "The exit" : "Exit \(exitNumber)") : "The fork"
        let move = switch prior {
        case "merge": "you merge"
        case "on_ramp": "you get on"
        case "off_ramp": "the exit before it"
        case "fork", "keep": "the split before it"
        default: "your turn"
        }
        return "\(what) is only \(distance) after \(move). It uses the \(lanes)."
    }
}
