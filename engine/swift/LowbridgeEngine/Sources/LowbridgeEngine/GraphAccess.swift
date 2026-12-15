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

extension Graph {
    /// Lanes in e's direction of travel (EDGE_ATTRS.lanes); nil when untagged.
    public func laneCount(_ e: Int) -> Int? {
        let n = Int(ld(rec(7, Int(ld(rec(4, e, 32, 16), UInt32.self)), 32, 14), UInt8.self))
        return n == 0 ? nil : n
    }
    /// Which optional attribute sections the file has (graph.md v1.2, v1.3).
    public var hasFeatures: Bool { sec[20] != nil }
    public var hasCurvature: Bool { sec[22] != nil }
    public var hasElevation: Bool { sec[23] != nil }
}

/// Per-edge attributes for the horizon (LB-045): conditional speed limits evaluated at `date` for `vehicle`, road features
/// with route.md's direction rules, and vehicle limits. The vehicle filter (a calendar lookup) is built only when an edge
/// has a conditional limit.
public final class EdgeAttributes {
    let g: Graph, vehicle: Vehicle?, date: Date
    lazy var vf = VehicleFilter(g, vehicle, at: date)
    public init(_ g: Graph, vehicle: Vehicle? = nil, at date: Date) { self.g = g; self.vehicle = vehicle; self.date = date }

    /// Posted limit of e with its conditions (route.md `speed_limits`); nil when not tagged.
    public func speedLimit(_ e: Int) -> SpeedLimit? { g.speedLimit(e) { self.vf.holds($0) } }

    /// Features on e in travel order, `frac` 0..1 (route.md `road_features`; an untagged stop or give-way only on a minor approach).
    public func features(_ e: Int) -> [(type: String, frac: Double, applies_to: String, detail: String)] {
        g.features(e).compactMap { f in
            guard f.type > 0, Int(f.type) < featureNames.count, !(f.dir == 0 && (f.type == 1 || f.type == 2) && !g.minorApproach(e, f.frac)) else { return nil }
            return (featureNames[Int(f.type)], f.frac, ["unknown", "this_direction", "all"][min(Int(f.dir), 2)], f.detail)
        }
    }

    /// Vehicle limits on e (metres or kilograms); `blocks` is whether the vehicle exceeds it, nil when the vehicle or its dimension is not known.
    public func limits(_ e: Int) -> [(type: String, value: Double, unit: String, blocks: Bool?)] {
        guard g.flags(e) & 0x100 != 0 else { return [] }
        let a = g.rec(7, Int(g.ld(g.rec(4, e, 32, 16), UInt32.self)), 32, 0), v = vehicle
        let rows: [(String, Int, Double, Double?)] = [("maxheight", 0, 0.01, v?.height_m), ("maxwidth", 2, 0.01, v?.width_m), ("maxlength", 4, 0.01, v?.length_m),
            ("maxweight", 6, 10, v?.weight_kg), ("maxweight_hgv", 8, 10, v.flatMap { $0.hgv == true ? $0.weight_kg : 0 }),
            ("maxaxleload", 10, 10, v?.axle_load_kg)]
        return rows.compactMap { (name, off, scale, x) in
            let raw = Double(g.ld(a + off, UInt16.self)), value = raw * scale
            return raw > 0 ? (name, (value * 100).rounded() / 100, scale < 1 ? "m" : "kg", x.map { $0 - value > 1e-6 }) : nil
        }
    }
}
