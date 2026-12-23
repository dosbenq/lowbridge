// The least the search charges for a road, from the road's own data alone (NAV-3): what lets a long trip leave roads out unseen
// (Cells/CellBound.swift, Cells/CellSkeleton.swift). It must follow `Engine.searchSetup`: a floor above the real cost would leave out the best road.
import Foundation

public struct SearchFloor {
    /// Least time over `weight_ms`, by the class index of `IntersectionModel` (graph road class; 10 link, 11 ferry and other).
    let factor: [Double]
    /// Delays at the controls that are certain to count.
    let signalMs: UInt32, stopMs: UInt32, giveWayMs: UInt32
    /// Minor-road preference, ms per m.
    let minor: Double

    public init(_ p: IntersectionParams = .init(), _ req: RouteRequest) {
        self.init(p, hgv: req.vehicle?.hgv ?? false, plain: req.options?.intersection_costs == false, traffic: req.traffic != nil)
    }

    /// `plain`: without intersection costs the weights are `weight_ms`. `traffic`: live speeds, for which less is counted.
    init(_ p: IntersectionParams = .init(), hgv: Bool = false, plain: Bool = false, traffic: Bool = false) {
        // Trucks choose their route by `TruckChoice`, never under `weight_ms`. For everything else a road outside towns is the fastest case: an urban one is never faster.
        let names = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service", "track", "link", "other"]
        factor = names.map { (plain || hgv ? 1 : p.rural_time_factor[$0] ?? 1) * (traffic ? 0.7 : 1) }
        let bare = plain || traffic
        signalMs = bare ? 0 : hgv ? IntersectionModel.TruckChoice.signalMs : UInt32(p.traffic_signals_s * 1000)
        stopMs = bare ? 0 : UInt32(min(p.stop_s, p.all_way_stop_s) * 1000)
        giveWayMs = bare ? 0 : UInt32(p.give_way_s * 1000)
        minor = plain || hgv ? 0 : p.minor_road_s_per_km
    }

    public func weight(_ ms: UInt32, roadClass: UInt8, flags: UInt16) -> UInt32 {
        let c = flags & EdgeFlag.ferry != 0 ? 11 : flags & EdgeFlag.link != 0 ? 10 : min(Int(roadClass), 11), f = factor[c]
        return f == 1 ? ms : UInt32(Double(ms) * f)
    }
    func preference(lengthDm: UInt32, roadClass: UInt8, flags: UInt16) -> UInt32 {
        minor > 0 && (5...9).contains(roadClass) && flags & (EdgeFlag.ferry | EdgeFlag.link) == 0 ? UInt32(Double(lengthDm) / 10 * minor) : 0
    }
    /// On the skeleton a road is a motorway or some other highway.
    var motorway: Double { min(factor[0], factor[10]) }
    var otherHighway: Double { min(factor[1], factor[2], factor[10]) }
}

extension Engine {
    /// What the search charged for `route` on top of its `duration_s`, in ms: avoided roads, the minor-road preference, and for a heavy truck the difference between
    /// the times it is chosen by and those reported (can be negative). With stops a leg does not know its share, so only what adds is counted and every leg may have cost it all.
    func searchPriceMs(_ route: Route, _ req: RouteRequest) -> Int64 {
        guard let ids = route.edge_ids, !ids.isEmpty else { return 0 }
        requestLock.lock(); defer { requestLock.unlock() }
        guard let (dep, _, cm) = try? checkedOptions(req, at: nil),
              let o = try? searchSetup(req, RequestContext(cancel: nil), departure: dep, cm: cm, at: nil).o, let s = o.searchCosts else { return 0 }
        let whole = (route.legs?.count ?? 1) > 1
        return ids.enumerated().reduce(0) { sum, x in
            let d = Int64(s.wt[x.element]) - Int64(o.costs?.wt[x.element] ?? graph.weightMs(x.element))
            return sum + (whole || x.offset == 0 || x.offset == ids.count - 1 ? max(d, 0) : d)  // the end roads are driven in part
        }
    }
    /// The same in seconds, for checking that no other route is better.
    public func searchPrice(_ route: Route, _ req: RouteRequest) -> Double { Double(searchPriceMs(route, req)) / 1000 }
}
