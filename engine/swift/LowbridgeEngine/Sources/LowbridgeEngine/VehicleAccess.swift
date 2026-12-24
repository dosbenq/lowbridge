// LB-025, kept apart from VehicleFilter.swift: axle-count fallback, destination-only access and
// the conditional_window warning.
//
// Destination-only roads (graph.md access bit 2, bit 1 for hgv) may only be driven at the start
// or end of a route. The search itself is unchanged: before it runs, every destination-only edge
// is closed except those reachable from the origin edge over destination-only edges alone (the
// first segment) and those that reach the destination edge over destination-only edges alone
// (the last segment). Limits: a route may leave the origin's destination-only area and re-enter
// it later (the region is open to the whole search). A point on an ordinary road whose only way out
// (or in) is a destination-only road gets no route from that rule; then, and only then, `openedAtEnds`
// opens the destination-only roads that close the point in (NAV-18, #341).
import Foundation

/// The nodes of a graph joined from cells that may have roads which are not loaded: those known from highway-level cells only, and those
/// where a road leaves the loaded local cells, or was left out of a thinned join (`cut`, one flag per node; empty when nothing was).
struct PartlyLoaded {
    var localNodes: Int, frontier: Set<Int>, cut: [Bool] = []
    var tiles: Set<CellTile> = [], zoom = 0  // the loaded local cells
    func contains(_ n: Int) -> Bool { n >= localNodes || (n < cut.count && cut[n]) || frontier.contains(n) }
    /// `contains`, or a cell within about 500 m of node n is not loaded: a one-way road coming in from it is not known here.
    func mayMiss(_ n: Int, _ at: (lat: Double, lon: Double)) -> Bool {
        contains(n) || [-0.005, 0.005].contains { d in [-0.005, 0.005].contains { !tiles.contains(cellTile(lat: at.lat + d, lon: at.lon + $0, zoom: zoom)) } }
    }
}

extension VehicleFilter {
    /// Axle-count condition `axles > threshold`. With no axle count in the request, the condition
    /// is assumed to hold for an hgv, like any missing dimension (LB-024: `unverified_limits`).
    func axlesHold(_ threshold: Int) -> Bool { v.axles.map { $0 > threshold } ?? hgv }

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
                let l = g.label(e), name = !l.name.isEmpty ? l.name : (!l.ref.isEmpty ? l.ref : "An unnamed road")
                let p = g.coord(node: g.source(e)), raw = g.string(g.ld(g.rec(11, i, 24, 16), UInt32.self))
                out.append(Warning(code: "conditional_window", message: "\(name): restriction \(now ? "ends" : "starts") within \((k + 1) * 15) min (\(raw))",
                                   location: Coordinate(lat: p.lat, lon: p.lon), maneuver_index: nil, osm_way_id: g.wayId(e)))
                seen.insert(g.wayId(e)); break
            }
        }
        return out
    }

    /// How much road (km, each direction counted) an area around an end of the route may hold and still count as closed in.
    static let endAreaKm = 80.0  // 40 km of two-way streets; measured areas: results/nav/NAV-18.md

    /// The area around an end of the route: every edge reachable from `nodes` (forward) or that reaches them (backward) without
    /// using a `closed` edge. Returns the closed edges at its rim, or nil when the end is not closed in: the area is larger than
    /// `endAreaKm`, or it reaches a node whose roads are not all loaded, so that nothing can be said about it (the cell router loads more).
    func rim(_ nodes: [Int], forward: Bool, closed: (UInt32) -> Bool) -> [UInt32]? {
        var seen = Set(nodes), queue = nodes, rim: [UInt32] = [], meters = 0.0
        while let n = queue.popLast() {
            if partlyLoaded?.contains(n) == true { return nil }
            func visit(_ e: Int) -> Bool {
                if closed(UInt32(e)) { rim.append(UInt32(e)); return true }
                meters += g.lengthM(e)
                let m = forward ? g.target(e) : g.source(e)
                if seen.insert(m).inserted { queue.append(m) }
                return meters <= Self.endAreaKm * 1000
            }
            if forward { for e in g.outEdges(n) where !visit(e) { return nil } }
            else { for j in Int(g.revFirst[n])..<Int(g.revFirst[n + 1]) where !visit(Int(g.revEdge[j])) { return nil } }
        }
        return rim
    }

    /// Destination-only edges (of `destClosed`) that the route may use after all, because an end lies in a small area that can only be left
    /// (or entered) over them: such a road is there for exactly that traffic. Edges in `hard` (closed for another reason) never open.
    /// Works outwards: when the area behind the opened roads is itself closed in by destination-only roads, those open too.
    func openedAtEnds(_ destClosed: Set<UInt32>, hard: Set<UInt32>, nodes: [Int], forward: Bool) -> Set<UInt32> {
        let may = destClosed.subtracting(hard)
        var open = Set<UInt32>()
        while let r = rim(nodes, forward: forward, closed: { hard.contains($0) || (destClosed.contains($0) && !open.contains($0)) }) {
            let new = r.filter { may.contains($0) }
            if new.isEmpty { break }
            open.formUnion(new)
        }
        return open
    }
}
