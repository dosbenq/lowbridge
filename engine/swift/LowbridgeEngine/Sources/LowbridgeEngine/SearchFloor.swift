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
    var motorwayInTown: Double { min(urban[0], urban[10]) }
    var otherHighwayInTown: Double { min(urban[1], urban[2], urban[10]) }
}

extension Engine {
    /// The searches `route` was made by: one a leg, each with its own departure time (Waypoints.swift), and the edges each used.
    private func searches(_ route: Route, _ req: RouteRequest) -> [(req: RouteRequest, at: Date?, edges: Range<Int>)] {
        let ids = route.edge_ids ?? [], points = (req.waypoints ?? []) + [req.destination]
        guard let legs = route.legs, points.count > 1, legs.count == points.count else { return [(req, nil, ids.indices)] }
        let depart = req.departure_time.flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        var offset = 0.0, out: [(RouteRequest, Date?, Range<Int>)] = []
        for (i, l) in legs.enumerated() {
            guard let from = l.from, let edges = l.edges else { return [(req, nil, ids.indices)] }
            var r = req
            r.waypoints = nil; r.origin = from; r.destination = Coordinate(lat: points[i].lat, lon: points[i].lon)
            out.append((r, depart.addingTimeInterval(offset), edges))
            offset += l.duration_s
        }
        return out
    }

    /// The floor for finding a better route than `route`: with the time of day of its search; with stops, the fastest any leg had.
    func searchFloor(_ route: Route, _ req: RouteRequest) -> SearchFloor {
        if req.options?.intersection_costs == false || req.vehicle?.hgv == true { return SearchFloor(intersectionParams, req) }
        guard let first = req.departure_time.flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return SearchFloor(intersectionParams, at: .midday) }
        let t = searches(route, req).map { s in
            intersections.timeOfDay(s.at ?? first, lon: s.req.origin.lon, km: dist((s.req.origin.lat, s.req.origin.lon), (s.req.destination.lat, s.req.destination.lon)) / 1000)
        }
        return SearchFloor(intersectionParams, at: TimeOfDay(street: t.map(\.street).min()!, freeway: t.map(\.freeway).min()!))
    }

    /// What the search charged for each leg of `route` on top of its `duration_s`, in ms: avoided roads, the minor-road preference, and for a heavy truck the difference
    /// between the times it is chosen by and those reported (can be negative). Never too little: a bound made from it must not leave out the best road.
    func searchPriceMs(_ route: Route, _ req: RouteRequest) -> [Int64] {
        requestLock.lock(); defer { requestLock.unlock() }
        let ids = route.edge_ids ?? []
        return searches(route, req).map { x in
            guard let (dep, _, cm) = try? checkedOptions(x.req, at: x.at),
                  let o = try? searchSetup(x.req, RequestContext(cancel: nil), departure: dep, cm: cm, at: x.at).o, let s = o.searchCosts else { return 0 }
            return x.edges.reduce(0) { sum, k in
                let d = Int64(s.wt[ids[k]]) - Int64(o.costs?.wt[ids[k]] ?? graph.weightMs(ids[k]))
                return sum + (k == x.edges.lowerBound || k == x.edges.upperBound - 1 ? max(d, 0) : d)  // the end roads are driven in part
            }
        }
    }
    /// The same in seconds, for checking that no other route is better.
    public func searchPrice(_ route: Route, _ req: RouteRequest) -> [Double] { searchPriceMs(route, req).map { Double($0) / 1000 } }
}
