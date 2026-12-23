// The least the search charges for a road, from the road's own data alone (NAV-3): what lets a long trip leave roads out unseen
// (Cells/CellBound.swift, Cells/CellSkeleton.swift). It must follow `Engine.searchSetup`: a floor above the real cost would leave out the best road.
import Foundation

public struct SearchFloor {
    /// Time over `weight_ms` by the class index of `IntersectionModel` (graph road class; 10 link, 11 ferry and other), outside towns: the least there is, as an urban road
    /// is never faster; and in towns, for a road known to be in one.
    let factor: [Double], urban: [Double]
    public let urbanJunctionsPerKm2: Double
    /// Delays at the controls that are certain to count.
    let signalMs: UInt32, stopMs: UInt32, giveWayMs: UInt32
    /// Minor-road preference, ms per m.
    let minor: Double

    /// Live traffic needs no other floor: it only slows roads down from these times (Traffic.swift).
    public init(_ p: IntersectionParams = .init(), _ req: RouteRequest) {
        self.init(p, hgv: req.vehicle?.hgv ?? false, plain: req.options?.intersection_costs == false)
    }

    /// `plain`: without intersection costs the weights are `weight_ms`. `at`: the time of day of the trip; nil: whatever it is.
    init(_ p: IntersectionParams = .init(), hgv: Bool = false, plain: Bool = false, at: TimeOfDay? = nil) {
        // Trucks choose their route by `TruckChoice`, never under `weight_ms`.
        let f = plain || hgv ? [Double](repeating: 1, count: 32) : IntersectionModel.factors(p, at ?? IntersectionModel.freeFlow(p))
        factor = Array(f[0..<12]); urban = Array(f[16..<28]); urbanJunctionsPerKm2 = p.urban_junctions_per_km2
        signalMs = plain ? 0 : hgv ? IntersectionModel.TruckChoice.signalMs : UInt32(p.traffic_signals_s * 1000)
        stopMs = plain ? 0 : UInt32(min(p.stop_s, p.all_way_stop_s) * 1000)
        giveWayMs = plain ? 0 : UInt32(p.give_way_s * 1000)
        minor = plain || hgv ? 0 : p.minor_road_s_per_km
    }
    var hasTowns: Bool { factor != urban }

    public func weight(_ ms: UInt32, roadClass: UInt8, flags: UInt16, town: Bool = false) -> UInt32 {
        let c = flags & EdgeFlag.ferry != 0 ? 11 : flags & EdgeFlag.link != 0 ? 10 : min(Int(roadClass), 11), f = town ? urban[c] : factor[c]
        return f == 1 ? ms : UInt32(Double(ms) * f)
    }
    public func preference(lengthDm: UInt32, roadClass: UInt8, flags: UInt16) -> UInt32 {
        minor > 0 && (5...9).contains(roadClass) && flags & (EdgeFlag.ferry | EdgeFlag.link) == 0 ? UInt32(Double(lengthDm) / 10 * minor) : 0
    }
    /// On the skeleton a road is a motorway or some other highway.
    var motorway: Double { min(factor[0], factor[10]) }
    var otherHighway: Double { min(factor[1], factor[2], factor[10]) }
}

extension Engine {
    /// The floor of `req` with its own time of day. A later leg of a trip with stops has another: any time of day then.
    func searchFloor(_ req: RouteRequest) -> SearchFloor {
        let plain = req.options?.intersection_costs == false, hgv = req.vehicle?.hgv ?? false
        guard !plain, !hgv, req.waypoints?.isEmpty != false else { return SearchFloor(intersectionParams, req) }
        let d = req.departure_time.flatMap { ISO8601DateFormatter().date(from: $0) }
        return SearchFloor(intersectionParams, at: d.map { intersections.timeOfDay($0, lon: req.origin.lon, km: dist((req.origin.lat, req.origin.lon), (req.destination.lat, req.destination.lon)) / 1000) } ?? .midday)
    }

    /// What the search charged for each leg of `route` on top of its `duration_s`, in ms: avoided roads, the minor-road preference, and for a heavy truck the difference
    /// between the times it is chosen by and those reported (can be negative). Never too little: a bound made from it must not leave out the best road.
    func searchPriceMs(_ route: Route, _ req: RouteRequest) -> [Int64] {
        let legs = route.legs ?? [], n = max(legs.count, 1)
        guard let ids = route.edge_ids, !ids.isEmpty else { return [Int64](repeating: 0, count: n) }
        requestLock.lock(); defer { requestLock.unlock() }
        guard let (dep, _, cm) = try? checkedOptions(req, at: nil),
              let setup = try? searchSetup(req, RequestContext(cancel: nil), departure: dep, cm: cm, at: nil), let s = setup.o.searchCosts else { return [Int64](repeating: 0, count: n) }
        func over(_ c: EdgeCosts?, _ e: Int) -> Int64 { Int64(s.wt[e]) - Int64(c?.wt[e] ?? graph.weightMs(e)) }
        if n == 1 {  // the end roads are driven in part
            return [ids.enumerated().reduce(0) { $0 + ($1.offset == 0 || $1.offset == ids.count - 1 ? max(over(setup.o.costs, $1.element), 0) : over(setup.o.costs, $1.element)) }]
        }
        // Later legs leave at another time of day: a truck's difference is largest at free flow. The price of an avoided road grows with its time, so there every leg may have cost it all.
        let base = setup.o.choice != nil ? intersections.baseCosts(IntersectionModel.freeFlow(intersections.params)) : setup.o.costs
        let each = ids.map { max(over(base, $0), 0) }
        if setup.avoid.any { return [Int64](repeating: each.reduce(0, +), count: n) }
        // Which roads a leg used, by distance; roads near its ends count for both legs, as a stop in the middle of a road shifts the count.
        let pad = 5000 + 2 * (ids.map { graph.lengthM($0) }.max() ?? 0)
        var out: [Int64] = [], from = 0.0
        for l in legs {
            let to = from + l.distance_m
            var at = -(route.start_offset_m ?? 0), sum: Int64 = 0
            for (k, e) in ids.enumerated() { let end = at + graph.lengthM(e); if end > from - pad && at < to + pad { sum += each[k] }; at = end }
            out.append(sum); from = to
        }
        return out
    }
    /// The same in seconds, for checking that no other route is better.
    public func searchPrice(_ route: Route, _ req: RouteRequest) -> [Double] { searchPriceMs(route, req).map { Double($0) / 1000 } }
}
