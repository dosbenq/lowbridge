// Roads whose direction or access changes by the hour (reversible lanes, rush-hour one-way streets, streets closed
// at set times). The graph cells do not carry those schedules (the builder reads a reversible motorway as one-way as
// drawn, any other reversible road as two-way, and ignores `oneway:conditional` and `vehicle:conditional`), so until
// the engine can follow the hours, a route keeps off them and says why. When there is no other way, or a trip starts
// or ends on one, it uses the road and tells the driver what to check. Never says it is safe.
//
// The OSM way ids are a list beside the graph, so the hosted cells need no rebuild: Resources/timed_roads.txt, made
// by scripts/ww/timed_roads.py.
import Foundation

enum TimedRoads {
    enum Kind: Character {
        case reversible = "r", hourlyOneWay = "o", closedAtTimes = "c"
        var reason: String {
            switch self {
            case .reversible: return "its direction changes by time of day"
            case .hourlyOneWay: return "it is one-way at certain hours"
            case .closedAtTimes: return "it closes at certain hours"
            }
        }
    }

    /// One "<way id> <kind letter>" per line; "#" starts a comment.
    static func parse(_ text: String) -> [UInt64: Kind] {
        var out: [UInt64: Kind] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: " ")
            if f.count >= 2, let id = UInt64(f[0]), let k = f[1].first.flatMap(Kind.init) { out[id] = k }
        }
        return out
    }

    static let bundled: [UInt64: Kind] = Bundle.module.url(forResource: "timed_roads", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(parse) ?? [:]
}

extension Engine {
    /// The timed roads of this graph, for a trip whose ends are not on them: `ends` are the way ids under the origin and
    /// destination, which stay open (the trip could not start or finish otherwise).
    func timedBlocks(ends: Set<UInt64>) -> [UInt32: Block] {
        var out: [UInt32: Block] = [:]
        for e in timedEdges where !ends.contains(graph.wayId(Int(e))) {
            guard let kind = timedRoads[graph.wayId(Int(e))] else { continue }
            out[e] = Block(limit: "timed", value: 0, timed: kind)
        }
        return out
    }

    /// One warning per road name for the timed roads the route still uses.
    func timedWarnings(_ edges: [Int]) -> [Warning] {
        var seen = Set<String>(), out: [Warning] = []
        for e in edges {
            guard let kind = timedRoads[graph.wayId(e)] else { continue }
            let name = roadName(e) ?? "an unnamed road"
            guard seen.insert(name).inserted else { continue }
            out.append(Warning(code: "timed_road_used",
                               message: "This route uses \(name), and \(kind.reason). Before you turn onto it, check the signs and signals and look for oncoming traffic.",
                               location: start(of: e), maneuver_index: nil, osm_way_id: graph.wayId(e)))
        }
        return out
    }
}
