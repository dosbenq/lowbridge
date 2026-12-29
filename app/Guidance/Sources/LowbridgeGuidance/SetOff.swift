import Foundation
import LowbridgeEngine

// Which way to start driving. GPS gives no direction while the car stands still, and a phone's compass can be well off inside a car,
// so until the car has moved along the route nothing is claimed about which way it faces: the driver gets a street to look for, and
// the marker has no point on it. Pure logic over the route and the road graph; the app draws it (ManeuverCard.swift).

/// Whether the car has shown which way it is going, since Start.
public struct SetOff: Equatable, Sendable {
    public enum State: Equatable, Sendable { case unknown, otherWay, known }
    /// Below this a GPS course means nothing.
    public static let moving_mps = 2.0
    /// Within `with_deg` of the route's direction is along it; beyond `against_deg`, the other way; between them (turning out of a
    /// driveway) says nothing.
    public static let with_deg = 60.0, against_deg = 120.0
    /// Moving fixes in a row before the direction is believed: one GPS course can be anything.
    public static let fixes = 2
    /// This far along the route, on it, settles it even with no course (a long crawl in traffic).
    public static let settled_m = 60.0
    /// Farther than this from the route line its direction says nothing about the car (a car park).
    public static let near_m = 25.0

    public private(set) var state = State.unknown
    private var along = 0, against = 0
    private var first_m: Double?

    public init() {}

    /// The card is up: the direction is not known and no fix is currently pointing along the route.
    public var asks: Bool { state != .known && along == 0 }

    /// Every fix while navigating. `course_deg`, `speed_mps`: negative when unknown. `route_deg`, `offset_m`, `traveled_m`: the
    /// route's direction where the car is snapped to it, the car's distance from the line, and the distance along it.
    public mutating func update(course_deg: Double, speed_mps: Double, route_deg: Double, offset_m: Double, traveled_m: Double) {
        guard state != .known else { return }
        let from = first_m ?? traveled_m
        first_m = from
        if offset_m <= Self.near_m && traveled_m - from >= Self.settled_m { state = .known; return }
        guard speed_mps >= Self.moving_mps, course_deg >= 0, offset_m <= Self.near_m else { along = 0; against = 0; return }
        let d = abs(course_deg - route_deg).truncatingRemainder(dividingBy: 360), off = min(d, 360 - d)
        along = off <= Self.with_deg ? along + 1 : 0
        against = off >= Self.against_deg ? against + 1 : 0
        if along >= Self.fixes { state = .known } else if against >= Self.fixes { state = .otherWay }
    }

    /// A new route mid-drive starts where the car is, so distance along it is counted afresh.
    public mutating func newRoute() { first_m = nil; along = 0; against = 0 }
}

/// The streets a driver can look for where the car stands: the road it is on and the first named cross street each way.
public struct SetOffStreets: Equatable, Sendable {
    public var road: String      // "" when unnamed
    public var ahead: String?    // the first cross street the route reaches on this road
    public var behind: String?   // the cross street at the corner just passed
    public var oneWay: Bool

    public init(road: String, ahead: String? = nil, behind: String? = nil, oneWay: Bool = false) {
        self.road = road; self.ahead = ahead; self.behind = behind; self.oneWay = oneWay
    }

    static let aheadFrom_m = 15.0, aheadWithin_m = 500.0, behindWithin_m = 200.0, onEdge_m = 35.0

    /// `edges`, `startOffset_m`: the route's `edge_ids` and where it starts on the first. `traveled_m`: how far along the route the car
    /// is, at `point`. nil when the edges are not this graph's.
    public static func of(graph g: Graph, edges: [Int], startOffset_m: Double, traveled_m: Double, at point: GeoPoint) -> SetOffStreets? {
        guard !edges.isEmpty, edges.allSatisfy({ $0 >= 0 && $0 < g.edgeCount }) else { return nil }
        var i = 0, start = -startOffset_m  // distance along the route to the start of edge i
        while i < edges.count - 1 && start + g.lengthM(edges[i]) <= traveled_m { start += g.lengthM(edges[i]); i += 1 }
        let here = edges[i]
        guard distance(point, to: g.shape(here)) <= onEdge_m else { return nil }  // another graph's ids, or lengths far out of step

        func refs(_ e: Int) -> Set<String> { Set(g.label(e).ref.split(separator: ";").map(String.init)) }
        func sameRoad(_ a: Int, _ b: Int) -> Bool {
            let x = g.label(a), y = g.label(b)
            if !x.name.isEmpty && x.name == y.name { return true }
            if !refs(a).isDisjoint(with: refs(b)) { return true }
            return (x.name + x.ref + y.name + y.ref).isEmpty
        }
        /// The biggest named road out of `node` that is not the road being driven.
        func cross(at node: Int, driving: Int, not other: String?) -> String? {
            g.outEdges(node)
                .filter { g.flags($0) & (EdgeFlag.link | EdgeFlag.roundabout) == 0 && !sameRoad($0, driving) }
                .map { (cls: g.roadClass($0), name: g.displayRoad($0)) }
                .filter { !$0.name.isEmpty && $0.name != other && $0.name != g.displayRoad(driving) }
                .min { ($0.cls, $0.name) < ($1.cls, $1.name) }?.name
        }

        let back = traveled_m - start
        let behind = back <= behindWithin_m ? cross(at: g.source(here), driving: here, not: nil) : nil
        var ahead: String?, end = start, k = i
        while k < edges.count {
            end += g.lengthM(edges[k])
            let d = end - traveled_m
            if d > aheadWithin_m { break }
            // A street the car is already on top of is nothing to drive toward. One with the same name as the street behind (a
            // crescent) would point both ways.
            if d >= aheadFrom_m, let name = cross(at: g.target(edges[k]), driving: edges[k], not: behind) { ahead = name; break }
            if k + 1 < edges.count && !sameRoad(edges[k], edges[k + 1]) { break }  // the route leaves the road: nothing past here is "ahead"
            k += 1
        }
        return SetOffStreets(road: g.displayRoad(here), ahead: ahead, behind: behind,
                             oneWay: g.twin(here) == nil && g.flags(here) & EdgeFlag.roundabout == 0)
    }

    private static func distance(_ p: GeoPoint, to shape: [(lat: Double, lon: Double)]) -> Double {
        let k = cos(p.latitude * .pi / 180) * 111_195
        var best = Double.infinity
        for (a, b) in zip(shape, shape.dropFirst()) {
            let ax = (a.lon - p.longitude) * k, ay = (a.lat - p.latitude) * 111_195
            let dx = (b.lon - a.lon) * k, dy = (b.lat - a.lat) * 111_195, len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
            best = min(best, hypot(ax + t * dx, ay + t * dy))
        }
        return best
    }
}

/// What the card says and what the voice says as the drive starts.
public struct SetOffWords: Equatable, Sendable {
    public var title: String
    public var detail: String?
    public var spoken: String?  // nil: the route's own "Head north on …" stands

    public init(title: String, detail: String? = nil, spoken: String? = nil) { self.title = title; self.detail = detail; self.spoken = spoken }

    /// `route_deg`: the route's direction where the car is. `offRoad`: the car is away from the road the route starts on.
    public static func of(_ streets: SetOffStreets?, route_deg: Double, offRoad: Bool, state: SetOff.State) -> SetOffWords {
        if state == .otherWay { return SetOffWords(title: "You are heading the other way", detail: "The route will update.") }
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let compass = names[((Int((route_deg + 22.5) / 45) % 8) + 8) % 8]
        let road = streets?.road ?? "", ahead = streets?.ahead
        if offRoad {
            return SetOffWords(title: road.isEmpty ? "First get to the blue line" : "First get to \(road)",
                               detail: ahead.map { "Then drive toward \($0)" } ?? "Then head \(compass)",
                               spoken: road.isEmpty ? nil : "Get to \(road)" + (ahead.map { ", then drive toward \($0)" } ?? ""))
        }
        if let ahead {
            let detail = streets?.behind.map { "\($0) should be behind you" }
                ?? (streets?.oneWay == true && !road.isEmpty ? "\(road) is one way: go with the traffic" : nil)
            return SetOffWords(title: "Start toward \(ahead)", detail: detail,
                               spoken: road.isEmpty ? "Start toward \(ahead)" : "Start on \(road) toward \(ahead)")
        }
        if streets?.oneWay == true {
            return SetOffWords(title: "Go the way traffic goes", detail: road.isEmpty ? "This road is one way" : "\(road) is one way")
        }
        return SetOffWords(title: road.isEmpty ? "Head \(compass)" : "Head \(compass) on \(road)",
                           detail: streets?.behind.map { "\($0) should be behind you" } ?? "Go the other way and the route updates")
    }
}
