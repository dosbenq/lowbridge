// NAV-22 (US-31): what the route-choice screen says about each route, as pure functions: facts measured from a route, the tags
// on its card, one plain sentence on why it is slower or faster than the fastest, and the arrive-by solver.
// Nothing here guesses: a tag appears only when the route carries the data for it (tolls == nil is "unknown", not "no tolls").
import Foundation

/// Whether the route clears the vehicle's own limits (height, weight, ...): the app fills it from the road warnings of that route.
public enum VehicleFit: Equatable { case fits, tight }

/// Numbers read off one route.
public struct RouteFacts: Equatable {
    public var duration_s: Double
    public var distance_m: Double
    /// Share of the distance on motorways and their links (0...1); nil when the graph is not at hand.
    public var highwayShare: Double?
    /// Turns the driver makes: `turn`, `u_turn` and `roundabout` maneuvers (a turn "straight" is not one).
    public var turns: Int
    /// nil: this engine does not report tolls; false: toll-free; true: has tolls.
    public var hasToll: Bool?
    public var tollNames: [String]
    /// Seconds of live-traffic delay inside `duration_s`; nil when no live traffic was applied to this route.
    public var trafficDelay_s: Double?
    public var vehicleFit: VehicleFit?

    public init(duration_s: Double, distance_m: Double, highwayShare: Double? = nil, turns: Int = 0, hasToll: Bool? = nil, tollNames: [String] = [],
                trafficDelay_s: Double? = nil, vehicleFit: VehicleFit? = nil) {
        self.duration_s = duration_s; self.distance_m = distance_m; self.highwayShare = highwayShare; self.turns = turns
        self.hasToll = hasToll; self.tollNames = tollNames; self.trafficDelay_s = trafficDelay_s; self.vehicleFit = vehicleFit
    }

    /// Facts of `route`; the highway share needs the graph the route's edge ids belong to.
    public static func make(_ route: Route, graph: Graph?, vehicleFit: VehicleFit? = nil) -> RouteFacts {
        var share: Double?
        if let g = graph, let ids = route.edge_ids, !ids.isEmpty, ids.allSatisfy({ $0 >= 0 && $0 < g.edgeCount }) {
            var total = 0.0, motorway = 0.0
            for e in ids { let l = g.lengthM(e); total += l; if g.roadClass(e) == 0 { motorway += l } }
            if total > 0 { share = motorway / total }
        }
        let turns = route.maneuvers.filter { m in
            switch m.type {
            case "turn": return m.modifier != "straight"
            case "u_turn", "roundabout": return true
            default: return false
            }
        }.count
        return RouteFacts(duration_s: route.duration_s, distance_m: route.distance_m, highwayShare: share, turns: turns,
                          hasToll: route.tolls?.has_toll, tollNames: route.tolls?.segments.map(\.name).filter { !$0.isEmpty } ?? [],
                          trafficDelay_s: route.traffic?.delay_s, vehicleFit: vehicleFit)
    }
}

public enum RouteChoice {
    static let mile = 1609.344

    /// Tags for each route, in the order given. `isTruck`: the profile has dimensions, so "fits" is worth saying.
    public static func tags(_ facts: [RouteFacts], isTruck: Bool) -> [[String]] {
        guard !facts.isEmpty else { return [] }
        let fastest = fastestIndex(facts)
        let minTurns = facts.map(\.turns).min() ?? 0
        let maxTurns = facts.map(\.turns).max() ?? 0
        return facts.indices.map { i in
            let f = facts[i]
            var t: [String] = []
            if i == fastest { t.append("Fastest") }
            if let toll = f.hasToll { t.append(toll ? "Tolls" : "No tolls") }
            if let h = f.highwayShare { t.append(h >= 0.5 ? "Mostly highway" : h < 0.1 ? "No highway" : "Some highway") }
            if facts.count > 1, f.turns == minTurns, maxTurns > minTurns { t.append("Fewer turns") }  // only when strictly fewer than another route
            if isTruck, let v = f.vehicleFit { t.append(v == .fits ? "Fits your vehicle" : "Tight for your vehicle") }
            return t
        }
    }

    /// The fastest route: the smallest duration, not "the first".
    public static func fastestIndex(_ facts: [RouteFacts]) -> Int {
        facts.indices.min { facts[$0].duration_s < facts[$1].duration_s } ?? 0
    }

    /// One plain sentence on how route `i` differs from the fastest: only measured differences, no guesses about traffic.
    public static func why(_ facts: [RouteFacts], _ i: Int) -> String {
        guard facts.indices.contains(i) else { return "" }
        let best = fastestIndex(facts), f = facts[i], b = facts[best]
        var reasons: [String] = []
        if i != best {
            if b.hasToll == true, f.hasToll == false { reasons.append("avoids the tolls") }
            else if f.hasToll == true, b.hasToll == false { reasons.append("uses a toll road") }
            if let fh = f.highwayShare, let bh = b.highwayShare, abs(fh - bh) >= 0.15 {
                reasons.append(fh < bh ? "stays off the highway more" : "uses more highway")
            }
            let dt = f.turns - b.turns
            if abs(dt) >= 2 { reasons.append("\(abs(dt)) \(dt < 0 ? "fewer" : "more") turns") }
            let dm = (f.distance_m - b.distance_m) / mile
            if abs(dm) >= 0.5 { reasons.append(String(format: "%.1f mi %@", abs(dm), dm < 0 ? "shorter" : "longer")) }
        }
        let df = Int(((f.duration_s - b.duration_s) / 60).rounded())
        if i == best {
            var s = "The fastest route right now"
            if let d = f.trafficDelay_s, d >= 120 { s += ", including \(Int((d / 60).rounded())) min of traffic" }
            return s + "."
        }
        let lead = df <= 0 ? "About the same time" : "\(df) min slower"
        return lead + (reasons.isEmpty ? " on a different road." : ": " + joined(reasons) + ".")
    }

    private static func joined(_ r: [String]) -> String {
        let s = r.prefix(3).map { $0 }
        if s.count <= 1 { return s.joined() }
        return s.dropLast().joined(separator: ", ") + " and " + s.last!
    }

    // MARK: arrive-by

    /// Departure for a wanted arrival, found by asking for the route at that departure (its duration depends on the hour) until the
    /// departure and the route agree to within `toleranceS`, at most `maxPasses` requests. `duration` returns the trip's seconds when it
    /// leaves at the given time (nil: no answer, stop). Result: the departure to use, the duration it was last measured at, and whether
    /// it agreed. If the answer would be in the past, the departure is `now` and the arrival is later than asked (`late_s`).
    public struct ArriveBy: Equatable {
        public var departure: Date
        public var duration_s: Double
        public var converged: Bool
        /// Seconds after the wanted arrival you get leaving as early as now allows; 0 when on time.
        public var late_s: Double
        public var passes: Int
    }

    public static func solveArriveBy(arrival: Date, now: Date, firstGuess_s: Double, toleranceS: Double = 120, maxPasses: Int = 3,
                                     duration: (Date) async -> Double?) async -> ArriveBy? {
        var dur = firstGuess_s
        var passes = 0
        var last: ArriveBy?
        while passes < maxPasses {
            let dep = max(arrival.addingTimeInterval(-dur), now)
            guard let measured = await duration(dep) else { return last }
            passes += 1
            let wanted = max(arrival.addingTimeInterval(-measured), now)
            let late = max(dep.addingTimeInterval(measured).timeIntervalSince(arrival), 0)
            let ok = abs(wanted.timeIntervalSince(dep)) <= toleranceS
            last = ArriveBy(departure: dep, duration_s: measured, converged: ok, late_s: late, passes: passes)
            if ok { return last }
            dur = measured
        }
        return last
    }
}
