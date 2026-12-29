// The exits ahead on a route's freeway stretches (docs/interfaces/exit_stops.md): where a ramp leaves, its posted number and
// what its sign says. Read from the graph along `edge_ids`; nothing new is stored or downloaded.
import Foundation

/// A place where a ramp leaves a freeway the route is on.
public struct HighwayExit: Equatable {
    /// Metres from the route start to the gore, where the ramp leaves.
    public var along_m: Double
    /// Posted exit number ("279", "12A"); empty when the ramp has none (service plazas, rest areas, some interchanges).
    public var number: String
    /// What the ramp's sign says: destination, else destination street or ref; "" when not mapped.
    public var sign: String
    /// The ramp's sign or name says rest area, service area or plaza, travel plaza or welcome center.
    public var isServiceArea: Bool
    /// A point on the ramp, up to `HighwayExit.rampPointM` past the gore.
    public var ramp: Coordinate

    public init(along_m: Double, number: String, sign: String, isServiceArea: Bool, ramp: Coordinate) {
        self.along_m = along_m; self.number = number; self.sign = sign; self.isServiceArea = isServiceArea; self.ramp = ramp
    }

    static let rampPointM = 250.0
    static let serviceWords = ["rest area", "service area", "service plaza", "travel plaza", "welcome center", "rest stop"]

    /// "279", "1E;1" -> "1E". Empty stays empty.
    static func firstNumber(_ ref: String) -> String {
        ref.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }
    static func signText(destination: String, street: String, ref: String) -> String {
        let s = [destination, street, ref].first { !$0.isEmpty } ?? ""
        return s.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    static func saysServiceArea(_ words: [String]) -> Bool {
        words.contains { w in let l = w.lowercased(); return serviceWords.contains { l.contains($0) } }
    }
    /// The same exit mapped as two gores close together (a collector road beside the freeway) is listed once, at the first.
    static func merged(_ exits: [HighwayExit]) -> [HighwayExit] {
        var out: [HighwayExit] = []
        for e in exits.sorted(by: { $0.along_m < $1.along_m }) {
            if let i = out.lastIndex(where: { e.along_m - $0.along_m < (e.number.isEmpty ? 50 : 1200) && $0.number == e.number }) {
                if out[i].sign.isEmpty { out[i].sign = e.sign }
                out[i].isServiceArea = out[i].isServiceArea || e.isServiceArea
                continue
            }
            out.append(e)
        }
        return out
    }
}

extension Engine {
    /// Metres from the route start to the end of each of its edges, measured as `detours` measures them; nil without usable `edge_ids`.
    private func edgeEnds(_ route: Route) -> (edges: [Int], ends: [Double])? {
        guard let E = route.edge_ids, !E.isEmpty, E.allSatisfy({ $0 >= 0 && $0 < graph.edgeCount }) else { return nil }
        var ends: [Double] = [], m = -(route.start_offset_m ?? 0)
        ends.reserveCapacity(E.count)
        for e in E { m += graph.lengthM(e); ends.append(m) }
        return (E, ends)
    }

    /// The first junction of the route at or after `atM`: what `detours` measures `leave_along_m` from, with `atM` as the window start.
    public func routeJunctionM(route: Route, atOrAfter atM: Double) -> Double {
        guard atM > 0, let r = edgeEnds(route) else { return 0 }
        return r.ends.first { $0 >= atM } ?? route.distance_m
    }

    /// Is the route on a freeway (not on a ramp) `atM` metres from its start?
    public func isOnFreeway(route: Route, atM: Double) -> Bool {
        guard let r = edgeEnds(route), let k = r.ends.firstIndex(where: { $0 > atM }) else { return false }
        let e = r.edges[k]
        return graph.roadClass(e) == 0 && graph.flags(e) & EdgeFlag.link == 0
    }

    /// The exits between `fromM` and `toM` of the route's length, in driving order: every ramp that leaves a motorway the route is
    /// on, and a numbered ramp that leaves a trunk road (an expressway with exit numbers).
    public func highwayExits(route: Route, fromM: Double, toM: Double) -> [HighwayExit] {
        guard let r = edgeEnds(route) else { return [] }
        let g = graph
        var out: [HighwayExit] = []
        for (k, e) in r.edges.enumerated() {
            let at = r.ends[k]
            if at > toM || at >= route.distance_m { break }
            let cls = g.roadClass(e)
            guard at >= fromM, cls <= 1, g.flags(e) & EdgeFlag.link == 0 else { continue }
            for o in g.outEdges(g.target(e)) where g.flags(o) & EdgeFlag.link != 0 {
                let l = g.label(o), s = g.signs(o)
                let number = HighwayExit.firstNumber(l.exitRef)
                if cls == 1 && number.isEmpty { continue }  // a turn slip on a surface highway is not an exit
                out.append(HighwayExit(along_m: at, number: number, sign: HighwayExit.signText(destination: l.destination, street: s.street, ref: s.ref),
                                       isServiceArea: HighwayExit.saysServiceArea([l.destination, l.name, s.street]), ramp: rampPoint(o)))
            }
        }
        return HighwayExit.merged(out)
    }

    /// A point on the ramp that starts with edge `first`, `rampPointM` along it (following link edges), clear of the freeway.
    private func rampPoint(_ first: Int) -> Coordinate {
        let g = graph
        var e = first, left = HighwayExit.rampPointM, seen: Set<Int> = [first]
        while true {
            let len = g.lengthM(e)
            if len >= left { break }
            let next = g.outEdges(g.target(e)).first { g.flags($0) & EdgeFlag.link != 0 && !seen.contains($0) }
            guard let n = next else { left = len; break }
            left -= len; e = n; seen.insert(n)
        }
        let pts = g.shape(e)
        var run = 0.0
        for i in 1..<pts.count {
            let dy = (pts[i].lat - pts[i - 1].lat) * 110_574, dx = (pts[i].lon - pts[i - 1].lon) * 111_320 * cos(pts[i].lat * .pi / 180)
            let d = (dx * dx + dy * dy).squareRoot()
            if run + d >= left {
                let t = d > 0 ? max(left - run, 0) / d : 0
                return Coordinate(lat: pts[i - 1].lat + (pts[i].lat - pts[i - 1].lat) * t, lon: pts[i - 1].lon + (pts[i].lon - pts[i - 1].lon) * t)
            }
            run += d
        }
        return Coordinate(lat: pts[pts.count - 1].lat, lon: pts[pts.count - 1].lon)
    }
}
