// Speed limits and road features along a route (LB-039; graph.md 1.2 FEATURES, route.md 1.2).
import Foundation

public struct SpeedCondition: Codable, Equatable {
    public var value: Int, unit: String
    public var when: String    // the tag's condition, e.g. "Mo-Fr 07:00-08:00"
    public var active: Bool?   // at departure_time; null when the condition could not be parsed (school days, ...)
}

public struct SpeedLimit: Codable, Equatable {
    public var from_m: Double, to_m: Double
    public var value: Int, unit: String  // "mph" or "km/h", as posted
    public var source: String            // "maxspeed", or "maxspeed:conditional" when an active condition sets `value`
    public var conditions: [SpeedCondition]
}

public struct RoadFeature: Codable {
    public var type: String
    public var distance_m: Double   // from the route start to the feature (to the start of a limit)
    public var length_m: Double     // 0 for point features; the stretch a limit covers
    public var location: Coordinate
    public var applies_to: String   // "this_direction", "all", "unknown"
    public var detail: String       // tag value, e.g. "hump", "animal_crossing", "all" for an all-way stop
    public var value: Double?, unit: String?  // limits: metres ("m") or kilograms ("kg")
    public var osm_way_id: UInt64
}

let featureNames = ["", "stop", "give_way", "traffic_signals", "level_crossing", "traffic_calming", "hazard", "speed_camera"]

extension Engine {
    /// Speed limits and features of the route pieces; `a0` is the fraction of the first edge before the origin.
    func roadInfo(_ pieces: [(e: Int, pts: [LL], part: Double)], _ a0: Double, _ vf: VehicleFilter) -> ([SpeedLimit], [RoadFeature]) {
        let g = graph
        var limits: [SpeedLimit] = [], feats: [RoadFeature] = [], open: [String: Int] = [:], d = 0.0
        func at(_ e: Int, _ f: Double) -> Coordinate {
            let p = cut(g.shape(e), f, f)[0]
            return Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6)
        }
        for (k, p) in pieces.enumerated() {
            let e = p.e, len = g.lengthM(e), a = k == 0 ? a0 : 0, b = a + p.part, end = d + len * p.part
            if var s = g.speedLimit(e, { vf.holds($0) }) {
                s.from_m = d; s.to_m = end
                if let l = limits.last, abs(l.to_m - d) < 0.01, l.value == s.value, l.unit == s.unit, l.source == s.source, l.conditions == s.conditions {
                    limits[limits.count - 1].to_m = end
                } else { limits.append(s) }
            }
            for f in g.features(e) where f.frac >= a - 1e-6 && f.frac <= b + 1e-6 && f.type < featureNames.count {
                if f.dir == 0 && (f.type == 1 || f.type == 2) && !g.minorApproach(e, f.frac) { continue }
                feats.append(RoadFeature(type: featureNames[Int(f.type)], distance_m: r1(d + (f.frac - a) * len), length_m: 0, location: at(e, f.frac),
                                         applies_to: ["unknown", "this_direction", "all"][min(Int(f.dir), 2)], detail: f.detail, osm_way_id: g.wayId(e)))
            }
            // Vehicle limits on this edge that the request can be checked against, merged into runs.
            let attr = g.rec(7, Int(g.ld(g.rec(4, e, 32, 16), UInt32.self)), 32, 0)
            var seen = Set<String>()
            for (name, off, x, scale) in vf.lim where vf.hasVehicle && (vf.hgv || x > 0) {
                let v = Double(g.ld(attr + off, UInt16.self)) * scale
                guard v > 0, g.flags(e) & 0x100 != 0 else { continue }
                seen.insert(name)
                if let i = open[name], feats[i].value == v { feats[i].length_m = r1(end - feats[i].distance_m); continue }
                open[name] = feats.count
                feats.append(RoadFeature(type: name, distance_m: r1(d), length_m: r1(end - d), location: at(e, a), applies_to: "this_direction",
                                         detail: "", value: v, unit: scale < 1 ? "m" : "kg", osm_way_id: g.wayId(e)))
            }
            open = open.filter { seen.contains($0.key) }
            d = end
        }
        for i in limits.indices { limits[i].from_m = r1(limits[i].from_m); limits[i].to_m = r1(limits[i].to_m) }
        return (limits, feats.sorted { $0.distance_m < $1.distance_m })
    }
}

extension Graph {
    /// Posted limit of edge e with its maxspeed:conditional rules, evaluated at the departure time.
    func speedLimit(_ e: Int, _ holds: (Int) -> Bool) -> SpeedLimit? {
        let g = self
        guard let base = g.maxspeed(e) else { return nil }
        var s = SpeedLimit(from_m: 0, to_m: 0, value: base.value, unit: base.mph ? "mph" : "km/h", source: "maxspeed", conditions: [])
        for i in g.conditionals(e) {
            let o = g.rec(11, i, 24, 0)
            guard g.ld(o, UInt8.self) == 7 else { continue }
            let mph = g.mph(g.ld(o + 20, UInt8.self) == 1), kmh = Double(g.ld(o + 4, UInt32.self))
            let raw = g.string(g.ld(o + 16, UInt32.self)), when = raw.split(separator: "@", maxSplits: 1).last.map(String.init) ?? raw
            let c = SpeedCondition(value: Int(mph ? (kmh / 1.609344).rounded() : kmh), unit: mph ? "mph" : "km/h",
                                   when: when.trimmingCharacters(in: CharacterSet(charactersIn: " ()")),
                                   active: g.ld(o + 2, UInt8.self) == 1 ? nil : holds(i))
            s.conditions.append(c)
            if c.active == true && s.source == "maxspeed" { s.value = c.value; s.unit = c.unit; s.source = "maxspeed:conditional" }
        }
        return s
    }

    /// Untagged stop / give-way: shown when it lies in the half of the edge nearer the target and, at the junction
    /// itself, unless the approach is a more important road than some other road there (that road gets the sign).
    func minorApproach(_ e: Int, _ frac: Double) -> Bool {
        let g = self
        guard frac >= 0.5 else { return false }
        guard frac > 1 - 1e-6 else { return true }
        let v = g.target(e), c = g.roadClass(e), w = g.wayId(e)
        let around = Array(g.outEdges(v)) + (Int(g.revFirst[v])..<Int(g.revFirst[v + 1])).map { Int(g.revEdge[$0]) }
        return !around.contains { g.wayId($0) != w && g.roadClass($0) > c && g.roadClass($0) != 255 }
    }
}

@inline(__always) func r1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
