// Vehicle restriction filter (LB-012): which edges and conditional turn bans apply to a vehicle
// at the departure time (graph.md: EDGE_ATTRS, CONDITIONALS, WEEK_MASKS; route.md: vehicle).
//
// Policy (LB-010 interpretations): limits the builder could not parse are 0 = unrestricted; a
// vehicle dimension the request omits is not checked (also in vehicle conditions); a conditional
// rule is an extra constraint and never opens a road; rules with parse=1 (week_mask NONE) always
// apply. Axle-count conditions use `vehicle.axles`; with no count they are assumed to hold (see
// `holds`). Destination-only access and the conditional_window warning: VehicleAccess.swift.
// Missing dimensions (LB-024): for an hgv, a height, width, length or weight the request omits is
// unknown, not zero: an edge limit on it closes the edge, and a vehicle condition on it is assumed
// to hold. The Block then carries `missing` (the request field) and the warning is `unverified_limits`.
// The same holds for a missing axle count (`vehicle.axles`) in `axles>N` conditions.
import Foundation

/// Why an edge is closed to the vehicle (limits in metres / kilograms).
struct Block {
    var limit: String, value: Double
    var vehicle: Double? = nil
    var conditional = false, assumed = false
    var missing: String? = nil  // request field that was omitted, so the limit could not be checked
    var timed: TimedRoads.Kind? = nil  // closed because it changes by the hour (TimedRoads.swift), not for this vehicle

    /// A limit checked against a known value that rests on an omitted field (an axle-count condition) names it too.
    var text: String { body + (vehicle != nil ? missing.map { " (\($0) not given)" } ?? "" : "") }

    private var body: String {
        func ftIn(_ m: Double) -> String { let i = Int((m * 100 / 2.54).rounded()); return "\(i / 12) ft \(i % 12) in" }
        func tons(_ kg: Double) -> String { String(format: "%.1f t", kg / 1000) }
        let gap = missing.map { " (\($0) not given)" } ?? ""  // an omitted field is named, never shown as 0
        let when = (conditional ? " at this time" : "") + gap
        let v = vehicle ?? 0, vh = vehicle == nil ? "\(missing ?? "") not given" : ""
        if let t = timed { return t.reason }
        switch limit {
        case "maxheight": return "\(ftIn(value)) clearance, vehicle " + (vh.isEmpty ? ftIn(v) : vh)
        case "maxwidth": return "\(ftIn(value)) wide, vehicle " + (vh.isEmpty ? ftIn(v) : vh)
        case "maxlength": return "\(ftIn(value)) long, vehicle " + (vh.isEmpty ? ftIn(v) : vh)
        case "maxweight", "maxweight_hgv": return "\(tons(value)) weight limit, vehicle " + (vh.isEmpty ? tons(v) : vh)
        case "maxaxleload": return "\(tons(value)) axle load limit, vehicle " + (vh.isEmpty ? tons(v) : vh)
        case "access": return "closed to motor vehicles" + when
        default: return "no \(limit == "hgv" ? "trucks" : limit == "hgv_articulated" ? "articulated trucks" : "hazardous loads")" + when
        }
    }
}

struct VehicleFilter {
    let g: Graph, v: Vehicle, hasVehicle: Bool
    let hgv, articulated, hazmat: Bool
    var weekBit: [Int] = []  // per METADATA.timezones entry: week-mask bit of the departure time
    /// name, EDGE_ATTRS offset, vehicle value in file units, file unit in metres / kilograms
    let lim: [(String, Int, Double, Double)]
    /// Request field behind each `lim` entry, and whether an hgv request omitted it (checked cautiously).
    static let field = ["height_m", "width_m", "length_m", "weight_kg", "weight_kg", "axle_load_kg"]
    let unknown: [Bool]
    var partlyLoaded: PartlyLoaded? = nil  // see VehicleAccess.swift

    init(_ g: Graph, _ vehicle: Vehicle?, at date: Date) {
        self.g = g; v = vehicle ?? Vehicle(); hasVehicle = vehicle != nil
        hgv = v.hgv ?? false; articulated = v.articulated ?? false; hazmat = v.hazmat ?? false
        let w = (v.weight_kg ?? 0) / 10
        lim = [("maxheight", 0, (v.height_m ?? 0) * 100, 0.01), ("maxwidth", 2, (v.width_m ?? 0) * 100, 0.01),
               ("maxlength", 4, (v.length_m ?? 0) * 100, 0.01), ("maxweight", 6, w, 10),
               ("maxweight_hgv", 8, hgv ? w : 0, 10), ("maxaxleload", 10, (v.axle_load_kg ?? 0) / 10, 10)]
        unknown = [hgv && v.height_m == nil, hgv && v.width_m == nil, hgv && v.length_m == nil,
                   hgv && v.weight_kg == nil, hgv && v.weight_kg == nil, false]  // axle load, axle count: see axlesHold
        weekBit = Self.weekBits(g, date)
    }

    /// Week-mask bit of `date` in each of the graph's timezones.
    static func weekBits(_ g: Graph, _ date: Date) -> [Int] {
        ((g.metadata["timezones"] as? [String]) ?? ["America/New_York"]).map { z in
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: z) ?? .gmt
            let c = cal.dateComponents([.weekday, .hour, .minute], from: date)
            return ((c.weekday! + 5) % 7) * 96 + c.hour! * 4 + c.minute! / 15  // Monday = 0
        }
    }

    /// Does CONDITIONALS record i hold for this vehicle (time window and vehicle condition) at the
    /// week-mask bits `wb` (default: the departure time)?
    func holds(_ i: Int, _ wb: [Int]? = nil) -> Bool {
        let weekBit = wb ?? self.weekBit
        let o = g.rec(11, i, 24, 0), wm = g.ld(o + 12, UInt32.self), c = Int(g.ld(o + 1, UInt8.self))
        if wm != NONE {
            let bit = weekBit[min(Int(g.ld(o + 3, UInt8.self)), weekBit.count - 1)]
            if g.ld(g.rec(12, Int(wm), 84, bit / 8), UInt8.self) >> UInt8(bit % 8) & 1 == 0 { return false }
        }
        if c == 0 { return true }
        // 1 weight, 2 length, 3 width, 4 height (file units), 5 axle count
        if c == 5 { return axlesHold(Int(g.ld(o + 8, UInt32.self))) }
        guard c <= 4 else { return false }
        let x = lim[[3, 2, 1, 0][c - 1]].2
        return unknown[[3, 2, 1, 0][c - 1]] || (x > 0 && x > Double(g.ld(o + 8, UInt32.self)))
    }

    /// The omitted request field a conditional's vehicle condition relied on (it was assumed to hold), if any.
    func unverified(_ i: Int) -> String? {
        let c = Int(g.ld(g.rec(11, i, 24, 0) + 1, UInt8.self))
        if c == 5 { return hgv && v.axles == nil ? "axles" : nil }
        return (1...4).contains(c) && unknown[[3, 2, 1, 0][c - 1]] ? Self.field[[3, 2, 1, 0][c - 1]] : nil
    }

    func block(_ e: Int) -> Block? {
        let f = g.flags(e), a = g.rec(7, Int(g.ld(g.rec(4, e, 32, 16), UInt32.self)), 32, 0)
        if hasVehicle && f & 256 != 0 {
            let acc = g.ld(a + 12, UInt16.self)
            if hgv && acc & 1 != 0 { return Block(limit: "hgv", value: 0) }
            if articulated && acc & 8 != 0 { return Block(limit: "hgv_articulated", value: 0) }
            if hazmat && acc & 16 != 0 { return Block(limit: "hazmat", value: 0) }
            for (n, (name, k, x, s)) in lim.enumerated() {
                let l = Double(g.ld(a + k, UInt16.self))
                if l > 0 && x - l > 1e-6 { return Block(limit: name, value: l * s, vehicle: x * s) }
                if l > 0 && unknown[n] { return Block(limit: name, value: l * s, missing: Self.field[n]) }
            }
        }
        guard f & 512 != 0 else { return nil }
        let first = Int(g.ld(a + 20, UInt32.self)), cnt = Int(g.ld(a + 24, UInt16.self))
        for i in first..<(first + cnt) where holds(i) { if let b = ruleBlock(i) { return b } }
        return nil
    }

    /// What CONDITIONALS record i closes to this vehicle once its time window and condition hold.
    func ruleBlock(_ i: Int) -> Block? {
        let o = g.rec(11, i, 24, 0), key = Int(g.ld(o, UInt8.self)), val = Double(g.ld(o + 4, UInt32.self))
        let assumed = g.ld(o + 2, UInt8.self) == 1, miss = unverified(i)
        switch key {
        case 0 where val == 0: return Block(limit: "access", value: 0, conditional: true, assumed: assumed, missing: miss)
        case 1 where val == 0 && hgv: return Block(limit: "hgv", value: 0, conditional: true, assumed: assumed, missing: miss)
        case 2 where val == 0 && articulated: return Block(limit: "hgv_articulated", value: 0, conditional: true, assumed: assumed, missing: miss)
        case 3...6:  // maxweight, maxweight_hgv, maxheight, maxlength
            let n = [3, 4, 0, 2][key - 3], (name, _, x, s) = lim[n]
            if val > 0 && x - val > 1e-6 { return Block(limit: name, value: val * s, vehicle: x * s, conditional: true, assumed: assumed, missing: miss) }
            if val > 0 && unknown[n] { return Block(limit: name, value: val * s, conditional: true, assumed: assumed, missing: Self.field[n]) }
        default: break
        }
        return nil
    }

    /// Blocked edges among `candidates` (edges with flag bit 8 and/or 9).
    func blocks(_ candidates: [UInt32]) -> [UInt32: Block] {
        var out: [UInt32: Block] = [:]
        for e in candidates { if let b = block(Int(e)) { out[e] = b } }
        return out
    }

    /// Turn restrictions that do not apply: conditional ones whose window or vehicle condition
    /// fails now, and ones the vehicle is exempt from (`except` bit 0 = hgv).
    func inactiveRestrictions() -> Set<Int> {
        var s = Set<Int>()
        for r in 0..<g.restrictionStats.total {
            let o = g.rec(13, r, 12, 0), c = g.ld(o + 8, UInt32.self)
            if (hgv && g.ld(o + 6, UInt16.self) & 1 != 0) || (c != NONE && !holds(Int(c))) { s.insert(r) }
        }
        return s
    }
}
