// Public graph accessors for the horizon provider (LB-043, LowbridgeHorizon), which lives outside this module.
import Foundation

extension Graph {
    /// NODE_FLAGS of node u (graph.md: bit 0 signals, 1 stop, 2 give_way, 3 mini_roundabout).
    public func nodeFlags(_ u: Int) -> UInt16 { ld(rec(2, u, 2, 0), UInt16.self) }
    /// OSM node id of node u; nil when the graph has no NODE_OSM_IDS section.
    public func nodeOsmId(_ u: Int) -> UInt64? { sec[17] == nil ? nil : ld(rec(17, u, 8, 0), UInt64.self) }
    /// Graph road class name (graph.md `road_class`).
    public func roadClassName(_ e: Int) -> String {
        let c = Int(roadClass(e))
        return c < 10 ? ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential",
                         "living_street", "service", "track"][c] : "other"
    }
    /// Display name as route.md `road` (no sign hints): motorways by ref, other roads by name, else ref.
    public func displayRoad(_ e: Int) -> String {
        let l = label(e), refs = signRefs(l.ref).joined(separator: " / ")
        return roadClass(e) == 0 && !refs.isEmpty ? refs : l.name.isEmpty ? refs : l.name
    }
    /// Does a turn restriction ban driving a -> b, given `before(k)`, the k-th edge driven before a (k >= 1, nil
    /// if unknown)? Only restrictions whose last pair is (a, b) are checked; a longer sequence bans a later turn.
    /// `inactive`: restrictions that do not apply (VehicleFilter); hgv-only bans apply only when `hgv`.
    public func bansTurn(_ a: Int, _ b: Int, hgv: Bool = false, inactive: Set<Int> = [], before: (Int) -> Int?) -> Bool {
        guard let list = restrPairs[UInt64(a) << 32 | UInt64(b)] else { return false }
        for (r, i) in list {
            let (seq, hgvOnly) = restriction(r)
            guard i == seq.count - 2, hgv || !hgvOnly, !inactive.contains(r) else { continue }
            if (0..<i).allSatisfy({ j in before(i - j).map { UInt32($0) == seq[j] } ?? false }) { return true }
        }
        return false
    }
}

extension Engine {
    /// Edges closed to the vehicle at `date`, and turn restrictions that do not apply to it (VehicleFilter.swift).
    public func vehicleClosures(_ v: Vehicle?, at date: Date = Date()) -> (blocked: Set<UInt32>, inactiveRestrictions: Set<Int>) {
        let vf = VehicleFilter(graph, v, at: date)
        return (Set(vf.blocks(v == nil ? condEdges : limitEdges).keys), vf.inactiveRestrictions())
    }
}
