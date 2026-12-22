// Learned edge costs (docs/interfaces/speeds.md). Turns the factors file into per-edge weight
// arrays that replace graph weight_ms in the search; the search itself is unchanged.
import Foundation

/// Edge weights (forward order and reverse-CSR order) for one time band, plus the per-trip constant.
public final class EdgeCosts {
    public let wt: [UInt32]; let revW: [UInt32]
    public let band: String, tripConstantS: Double
    /// Delays (ms) included in `wt` that sit at the end of the edge (junction controls, TurnCosts.swift): a partial first or
    /// last edge pays them in full only when it reaches the end, instead of pro rata.
    let endDelayMs: [Int: UInt32]
    /// Driving time (ms, without end delays) of an edge on an empty road, where the model knows it: what live speeds, given as a share of free
    /// flow, are applied to (Traffic.swift). nil: the weights themselves are free flow.
    let freeMs: ((Int) -> Double)?
    /// Names this table in caches. (An object's address is reused once it is gone, so it cannot.)
    let id: Int
    private static let lock = NSLock()
    private static var last = 0
    init(wt: [UInt32], revW: [UInt32], band: String, tripConstantS: Double, endDelayMs: [Int: UInt32] = [:], freeMs: ((Int) -> Double)? = nil) {
        self.wt = wt; self.revW = revW; self.band = band; self.tripConstantS = tripConstantS; self.endDelayMs = endDelayMs; self.freeMs = freeMs
        id = Self.lock.withLock { Self.last += 1; return Self.last }
    }
    /// Time of the part [a, b] of edge e (fractions of its length). A point within 0.1% of the end (a snap onto the junction)
    /// reaches the end.
    func partMs(_ e: Int, _ a: Double, _ b: Double) -> Int64 {
        guard let d = endDelayMs[e] else { return Int64((Double(wt[e]) * (b - a)).rounded()) }
        return Int64((Double(wt[e] - min(d, wt[e])) * (b - a)).rounded()) + (reachesEnd(b) ? Int64(d) : 0)
    }
    @inline(__always) func reachesEnd(_ b: Double) -> Bool { b >= 0.999 }
}

public struct SpeedsError: Error { public var message: String }

public final class CostModel {
    struct Band { var factor: [Double]; var constantS: Double; var signalS: Double }  // factor by class group
    let graph: Graph
    let groups: [String]
    let classGroup: [Int]          // graph road_class code -> index into groups, -1 = no learned factor
    let allDay: Band
    let bands: [String: Band]      // "weekday_midday" -> factors, low-count cells already replaced
    let hours: [(name: String, from: Int, to: Int)]
    let timeZone: TimeZone
    let fallbackCells: Int
    var cache: [String: EdgeCosts] = [:]
    /// Training trips a (band, class) cell needs before it is trusted; below it the all-day factor is used.
    public static let minCellTrips = 500
    static let roadClassNames = ["motorway", "trunk", "primary", "secondary", "tertiary",
                                 "unclassified", "residential", "living_street", "service", "track"]

    public init(path: String, graph: Graph) throws {
        func bad(_ m: String) -> SpeedsError { SpeedsError(message: "\(path): \(m)") }
        guard let data = FileManager.default.contents(atPath: path),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw bad("not readable JSON") }
        guard j["version"] as? Int == 1, let cls = j["classes"] as? [String: [String]] else { throw bad("unsupported version or no classes") }
        self.graph = graph
        let groups = cls.keys.sorted()
        self.groups = groups
        classGroup = CostModel.roadClassNames.map { n in groups.firstIndex { cls[$0]!.contains(n) } ?? -1 }
        func band(_ o: Any?, _ constant: Any?, _ signal: Any?) throws -> Band {
            guard let f = o as? [String: Double], let c = constant as? Double, let s = signal as? Double,
                  groups.allSatisfy({ f[$0] != nil && f[$0]! > 0 }) else { throw bad("incomplete factor table") }
            return Band(factor: groups.map { f[$0]! }, constantS: c, signalS: s)
        }
        guard let ad = j["all_day"] as? [String: Any] else { throw bad("no all_day") }
        let all = try band(ad["factor"], ad["trip_constant_s"], ad["signal_penalty_s"])
        allDay = all
        var b: [String: Band] = [:], fb = 0
        if let bb = j["by_band"] as? [String: Any], let tables = bb["factor"] as? [String: [String: Double]] {
            let counts = bb["train_trips_with_30s_on_class"] as? [String: [String: Int]] ?? [:]
            for (name, t) in tables {
                var x = try band(t, bb["trip_constant_s"], bb["signal_penalty_s"])
                for (i, g) in groups.enumerated() where (counts[name]?[g] ?? 0) < CostModel.minCellTrips { x.factor[i] = all.factor[i]; fb += 1 }
                b[name] = x
            }
        }
        bands = b; fallbackCells = fb
        guard let bl = j["bands_local_time"] as? [String: Any], let h = bl["hours"] as? [String: [Int]] else { throw bad("no bands_local_time") }
        hours = h.map { ($0.key, $0.value[0], $0.value[1]) }
        timeZone = (graph.metadata["timezones"] as? [String]).flatMap { $0.first.flatMap(TimeZone.init(identifier:)) } ?? .current
    }

    /// "weekday_midday" etc. in the graph's local time. nil `departure` means now.
    public func bandName(_ departure: Date?) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let c = cal.dateComponents([.weekday, .hour], from: departure ?? Date())
        let day = (c.weekday! == 1 || c.weekday! == 7) ? "weekend" : "weekday"
        let h = c.hour!
        return day + "_" + (hours.first { h >= $0.from && h < $0.to }?.name ?? "midday")
    }

    /// Weights for the band of `departure`; `allDayOnly` skips the band table. Cached per band.
    public func costs(departure: Date?, allDayOnly: Bool = false) -> EdgeCosts {
        let name = allDayOnly ? "all_day" : bandName(departure)
        if let c = cache[name] { return c }
        let b = allDayOnly ? allDay : bands[name] ?? allDay
        let g = graph, m = g.edgeCount
        let sigMs = b.signalS * 1000
        let fac = classGroup.map { $0 < 0 ? 1.0 : b.factor[$0] } + [1.0]
        var wt = [UInt32](repeating: 0, count: m)
        for e in 0..<m {
            let rc = Int(g.roadClass(e)), f = fac[rc < classGroup.count ? rc : classGroup.count]
            let sig = g.ld(g.rec(2, g.target(e), 2, 0), UInt16.self) & 1 != 0 ? sigMs : 0  // NODE_FLAGS bit 0
            wt[e] = UInt32(max(1, (Double(g.weightMs(e)) * f + sig).rounded()))
        }
        let c = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: name, tripConstantS: b.constantS)
        cache[name] = c
        return c
    }
}
