// LB-025, kept apart from VehicleFilter.swift: axle-count fallback, destination-only access and
// the conditional_window warning.
//
// Destination-only roads (graph.md access bit 2, bit 1 for hgv) may only be driven at the start
// or end of a route. The search itself is unchanged: before it runs, every destination-only edge
// is closed except those reachable from the origin edge over destination-only edges alone (the
// first segment) and those that reach the destination edge over destination-only edges alone
// (the last segment). Limits: a route may leave the origin's destination-only area and re-enter
// it later (the region is open to the whole search), and a point that snaps to an ordinary road
// next to a destination-only junction cannot start on that junction's destination-only roads.
import Foundation

extension VehicleFilter {
    /// Axle-count condition `axles > threshold`. With no axle count in the request, the condition
    /// is assumed to hold when a vehicle was given (cautious; a plain car is not checked).
    /// LB-024's missing-dimension policy (`unverified_limits`) replaces this one line.
    func axlesHold(_ threshold: Int) -> Bool { v.axles.map { $0 > threshold } ?? hasVehicle }

    /// Is edge e destination-only for this vehicle?
    func destinationOnly(_ e: Int) -> Bool {
        guard g.flags(e) & 256 != 0 else { return false }
        let acc = g.ld(g.rec(7, Int(g.ld(g.rec(4, e, 32, 16), UInt32.self)), 32, 12), UInt16.self)
        return acc & 4 != 0 || (hgv && acc & 2 != 0)
    }

    /// Destination-only edges among `candidates` that the route may not use, given the snapped
    /// origin edges and destination edges (each side with its twin).
    func closedDestinationOnly(_ candidates: [UInt32], origin: [Int], destination: [Int]) -> Set<UInt32> {
        let all = Set(candidates.filter { destinationOnly(Int($0)) })
        if all.isEmpty { return [] }
        /// Destination-only edges reachable from `seeds` over destination-only edges alone, forward or backward.
        func spread(_ seeds: [Int], forward: Bool) -> Set<UInt32> {
            var seen = Set<UInt32>(), queue: [Int] = []
            func visit(_ e: Int) { if all.contains(UInt32(e)), seen.insert(UInt32(e)).inserted { queue.append(e) } }
            seeds.forEach(visit)
            while let e = queue.popLast() {
                if forward { for k in g.outEdges(g.target(e)) { visit(k) } }
                else { let u = g.source(e); for j in Int(g.revFirst[u])..<Int(g.revFirst[u + 1]) { visit(Int(g.revEdge[j])) } }
            }
            return seen
        }
        return all.subtracting(spread(origin, forward: true)).subtracting(spread(destination, forward: false))
    }

    /// `conditional_window`: roads on the route with a time rule that would close them to this
    /// vehicle, whose window starts (or ends) within the trip, at least the next 60 minutes.
    /// The departure time is fixed for the whole route (v1), so these are only warnings.
    func windowWarnings(_ edges: [Int], departure: Date, durationS: Double) -> [Warning] {
        let steps = min(96, Int((max(3600, durationS) / 900).rounded(.up)))
        let later = (1...steps).map { Self.weekBits(g, departure.addingTimeInterval(Double($0) * 900)) }
        var seen = Set<UInt64>(), out: [Warning] = []
        for e in edges where g.flags(e) & 512 != 0 && !seen.contains(g.wayId(e)) {
            let a = g.rec(7, Int(g.ld(g.rec(4, e, 32, 16), UInt32.self)), 32, 0)
            let first = Int(g.ld(a + 20, UInt32.self)), cnt = Int(g.ld(a + 24, UInt16.self))
            for i in first..<(first + cnt) where g.ld(g.rec(11, i, 24, 12), UInt32.self) != NONE && ruleBlock(i) != nil {
                let now = holds(i)
                guard let k = later.firstIndex(where: { holds(i, $0) != now }) else { continue }
                let l = g.label(e), name = l.name.isEmpty ? (l.ref.isEmpty ? "way \(g.wayId(e))" : l.ref) : l.name
                let p = g.coord(node: g.source(e)), raw = g.string(g.ld(g.rec(11, i, 24, 16), UInt32.self))
                out.append(Warning(code: "conditional_window", message: "\(name): restriction \(now ? "ends" : "starts") within \((k + 1) * 15) min (\(raw))",
                                   location: Coordinate(lat: p.lat, lon: p.lon), maneuver_index: nil, osm_way_id: g.wayId(e)))
                seen.insert(g.wayId(e)); break
            }
        }
        return out
    }
}
