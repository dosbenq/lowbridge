// Avoid tolls, highways and ferries (LB-052, route.md options.avoid_*). A soft preference: flagged edges cost
// 10x their time plus a minute in the search, so the route detours when any reasonable detour exists and still
// goes through them when it must (the response then warns). The penalty is never part of `duration_s`.
import Foundation

struct Avoid {
    var tolls = false, highways = false, ferries = false
    var any: Bool { tolls || highways || ferries }
    var key: String { "\(tolls)\(highways)\(ferries)" }
    static let capMs = 50_000_000  // per edge (weights are UInt32); search keys are Int64, so a long path of penalised edges cannot overflow

    func tolls(_ g: Graph, _ e: Int) -> Bool { tolls && g.flags(e) & EdgeFlag.toll != 0 }
    func highways(_ g: Graph, _ e: Int) -> Bool { highways && g.roadClass(e) == 0 }  // motorways and their links
    func ferries(_ g: Graph, _ e: Int) -> Bool { ferries && g.flags(e) & EdgeFlag.ferry != 0 }
    func hits(_ g: Graph, _ e: Int) -> Bool { tolls(g, e) || highways(g, e) || ferries(g, e) }
}

extension Engine {
    /// Search weights with the penalty added, on top of `base` (learned costs) or the graph weights.
    func avoidCosts(_ a: Avoid, base: EdgeCosts?) -> EdgeCosts {
        let k = a.key + (base.map { "\($0.id)" } ?? "")
        if let c = avoidCache[k] { return c }
        let g = graph, w = base?.wt ?? g.wt
        var wt = w
        for e in 0..<g.edgeCount where a.hits(g, e) { wt[e] = UInt32(min(Int(w[e]) * 10 + 60_000, Avoid.capMs)) }
        if avoidCache.count >= 4 { avoidCache.removeAll() }  // tables of other times of day
        let c = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: base?.band ?? "base", tripConstantS: base?.tripConstantS ?? 0,
                          endDelayMs: base?.endDelayMs ?? [:])
        avoidCache[k] = c
        return c
    }

    /// What the search charged for the roads `options` avoid on `route` (edge ids of this graph), in seconds, on top of `duration_s`: for checking that no other route is better.
    public func avoidPrice(_ route: Route, _ options: RouteOptions?) -> Double {
        let a = Avoid(tolls: options?.avoid_tolls ?? false, highways: options?.avoid_highways ?? false, ferries: options?.avoid_ferries ?? false)
        return a.any ? Double(price(of: a, on: route.edge_ids ?? [])) / 1000 : 0
    }

    /// What the search charged for the avoided roads among `edges`, in ms, on top of their time (NAV-1, long trips from cells).
    func price(of a: Avoid, on edges: [Int]) -> UInt64 {
        let c = avoidCosts(a, base: intersections.baseCosts()), b = intersections.baseCosts()
        return edges.reduce(0) { $0 + UInt64(c.wt[$1] - min(b.wt[$1], c.wt[$1])) }
    }

    /// NAV-6: a route that is not avoiding tolls says which toll roads it uses (one `toll_road` warning per road name), so the driver is not surprised at a plaza.
    func tollWarnings(_ a: Avoid, _ edges: [Int]) -> [Warning] {
        guard !a.tolls else { return [] }  // the toll roads still used after "avoid tolls" are `toll_not_avoided`
        var seen = Set<String>(), out: [Warning] = []
        for e in edges where graph.flags(e) & EdgeFlag.toll != 0 {
            let l = graph.label(e), name = [l.ref, l.name].first { !$0.isEmpty }.map { formatRef($0.split(separator: ";").first.map(String.init) ?? $0) } ?? "way \(graph.wayId(e))"
            guard seen.insert(name).inserted else { continue }
            let p = graph.coord(node: graph.source(e))
            out.append(Warning(code: "toll_road", message: "This route uses the toll road \(name)", location: Coordinate(lat: p.lat, lon: p.lon), maneuver_index: nil, osm_way_id: graph.wayId(e)))
        }
        return out
    }

    /// One warning per road name and kind for the avoided kinds the route still uses.
    func avoidWarnings(_ a: Avoid, _ edges: [Int]) -> [Warning] {
        var seen = Set<String>(), out: [Warning] = []
        for e in edges {
            for (code, what, on) in [("toll_not_avoided", "toll road", a.tolls(graph, e)), ("highway_not_avoided", "highway", a.highways(graph, e)),
                                     ("ferry_not_avoided", "ferry", a.ferries(graph, e))] where on {
                let l = graph.label(e)
                let name = (code == "highway_not_avoided" ? [l.ref, l.name] : [l.name, l.ref]).first { !$0.isEmpty } ?? "way \(graph.wayId(e))"
                guard seen.insert(code + name).inserted else { continue }
                let p = graph.coord(node: graph.source(e))
                out.append(Warning(code: code, message: "Could not avoid the \(what) \(name)", location: Coordinate(lat: p.lat, lon: p.lon),
                                   maneuver_index: nil, osm_way_id: graph.wayId(e)))
            }
        }
        return out
    }
}
