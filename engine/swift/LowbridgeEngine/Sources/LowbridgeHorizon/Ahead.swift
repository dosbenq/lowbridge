// "What's ahead" (LB-047): one feed for the speed limit, road features, vehicle limits, curves and the next turn, read
// from the horizon alone, with a route (route mode: the route is the main path) or without. Pure logic: a store that
// consumes horizon messages and, once per batch, a plain `AheadState` for the badge, the warning chip and a future
// CarPlay cluster. Views never read the route response or the horizon's paths. See results/m5/LB-047.md.
import Foundation
import LowbridgeEngine

public struct AheadConfig {
    public var features_m = 500.0, restriction_m = 1000.0, curve_m = 400.0, maneuver_m = 1000.0
    /// A junction is a turn (a maneuver hint) when its continuation turns by at least this much.
    public var minTurn_deg = 30.0
    public init() {}
}

public struct SpeedLimitAhead: Equatable {
    public struct Change: Equatable { public var value: Int?; public var distance_m: Double }
    public var value: Int?            // as posted, in `unit`; nil: no posted limit here
    public var unit: String?
    public var limit_mps: Double?
    public var conditional: Bool      // a maxspeed:conditional rule is in force
    public var next: Change?          // the next change of the limit within `features_m`
    /// NAV-6: no sign is mapped on this stretch, so this is the last posted limit of the same road, carried forward (a limit holds until the next sign). `value` stays what it was.
    public var inferred = false
}
public struct FeatureAhead: Equatable {  // horizon `road_feature`: stop, give_way, traffic_signals, level_crossing, traffic_calming, hazard, speed_camera
    public var type: String, applies_to: String, detail: String
    public var distance_m: Double
    public var location: HorizonCoordinate  // where it is: with `type`, what a reader says once per place (LB-046)
}
public struct RestrictionAhead: Equatable {  // horizon `restriction`: maxheight, maxwidth, maxlength, maxweight, ...
    public var type: String, unit: String
    public var value: Double, distance_m: Double, length_m: Double  // distance 0: the car is in it
    public var blocks_vehicle: Bool?  // nil: vehicle (or its dimension) not known
    public var key: String            // the limit's place on the ground (way and type), the same on every fix (LB-046)
}
public struct CurveAhead: Equatable {
    public var direction: String, radius_m: Double, advisory_mps: Double
    public var distance_m: Double, length_m: Double
    /// The advisory speed is below the limit in force at the curve (the reader's comparison, horizon.md "curve").
    public var belowLimit: Bool
    public var key: String            // the curve's place on the ground (way and offset along it), the same on every fix (LB-046)
}
public struct ManeuverAhead: Equatable {  // the next junction whose continuation turns
    public var distance_m: Double
    public var turn_angle_deg: Double     // positive right
    public var road: String
    public var control: String?           // traffic_signals, stop, give_way, none
    public var lane_indices: [Int]?       // lanes (left to right in `approach_lanes`) that take the turn
    public var probability: Double        // 1 on a route; free drive: how likely the car takes it
    public var direction: String { turn_angle_deg > 0 ? "right" : "left" }
}

public struct AheadState: Equatable {
    public var mode = "free"          // "free" or "route", from the horizon's meta
    public var speedLimit: SpeedLimitAhead?
    public var features: [FeatureAhead] = []  // within `features_m`, nearest first; `features.first` is the next one
    public var restriction: RestrictionAhead? // nearest limit that does not clear the vehicle (or whose clearance is unknown)
    public var curve: CurveAhead?
    public var maneuver: ManeuverAhead?
    public init() {}
}

/// Consumes horizon messages; `state` is derived once per `apply`, after the whole batch (the position message comes
/// before the extend and update messages of its fix).
public struct AheadFeed {
    public var config = AheadConfig()
    /// How far past the last posted limit it is carried over an unsigned stretch of the same road.
    static let carryLimit_m = 5000.0
    public private(set) var store = HorizonStore()
    public private(set) var state = AheadState()
    public init() {}

    /// Applies a batch. Throws on a gap or a bad message (then ask the provider to `resync()`; a `reset` recovers).
    @discardableResult public mutating func apply(_ messages: [HorizonMessage]) throws -> AheadState {
        for m in messages { try store.apply(m) }
        if !messages.isEmpty { state = Self.state(store, config) }
        return state
    }

    /// NAV-6 (US-15): the limit to show where the spot in force (`cur`) has none: the last posted one, when the road at `at` is the road it was posted
    /// on (same display name and class) and it was posted at most `carryLimit_m` back. A posted limit holds until the next sign.
    static func carried(from cur: SpeedSpot, at: Double, speeds: [SpeedSpot], roads: [RoadSpot]) -> SpeedSpot? {
        guard let prior = speeds.last(where: { $0.at_m < cur.at_m && $0.value != nil }), at - prior.at_m <= carryLimit_m else { return nil }
        func road(_ x: Double) -> RoadSpot? { roads.last { $0.at_m <= x } }
        guard let a = road(prior.at_m), let b = road(at), a.road_class == b.road_class, !b.road.isEmpty, a.road == b.road else { return nil }
        return prior
    }

    public static func state(_ store: HorizonStore, _ c: AheadConfig = .init()) -> AheadState {
        var s = AheadState()
        s.mode = store.meta?.mode ?? "free"
        guard let pos = store.position, let p = store.mainPath else { return s }
        let at = pos.offset_m, pr = p.profiles

        /// The step profile's spot in force at `x`.
        func limit(_ x: Double) -> SpeedSpot? { pr.speed_limit?.spots.last { $0.at_m <= x } }
        if var cur = limit(at) {
            var inferred = false
            if cur.value == nil, let prior = Self.carried(from: cur, at: at, speeds: pr.speed_limit?.spots ?? [], roads: pr.road?.spots ?? []) { cur = prior; inferred = true }
            let next = pr.speed_limit?.spots.first { $0.at_m > at && $0.at_m - at <= c.features_m && ($0.value, $0.unit) != (cur.value, cur.unit) }
            s.speedLimit = SpeedLimitAhead(value: cur.value, unit: cur.unit, limit_mps: cur.limit_mps, conditional: cur.source == "maxspeed:conditional",
                                           next: next.map { .init(value: $0.value, distance_m: $0.at_m - at) }, inferred: inferred)
        }
        s.features = (pr.road_feature?.spots ?? []).filter { $0.at_m >= at && $0.at_m - at <= c.features_m }
            .map { FeatureAhead(type: $0.type, applies_to: $0.applies_to, detail: $0.detail, distance_m: $0.at_m - at, location: $0.location) }
        if let r = pr.restriction?.spots.first(where: { $0.span_end >= at && $0.at_m - at <= c.restriction_m && $0.blocks_vehicle != false }) {
            s.restriction = RestrictionAhead(type: r.type, unit: r.unit, value: r.value, distance_m: max(r.at_m - at, 0), length_m: r.length_m, blocks_vehicle: r.blocks_vehicle,
                                       key: "\(r.type)@way\(r.osm_way_id)")
        }
        if let k = pr.curve?.spots.first(where: { $0.span_end > at && $0.at_m - at <= c.curve_m }) {
            s.curve = CurveAhead(direction: k.direction, radius_m: k.radius_m, advisory_mps: k.advisory_mps, distance_m: max(k.at_m - at, 0), length_m: k.length_m,
                                 belowLimit: limit(max(k.at_m, at))?.limit_mps.map { k.advisory_mps < $0 } ?? true,
                                 key: p.edges.last { $0.start_m <= k.at_m }.map { "curve@way\($0.osm_way_id)+\(Int((k.at_m - $0.start_m) / 10))" } ?? "curve@\(Int(k.at_m))")
        }
        if let j = p.junctions.first(where: { j in j.offset_m > at && j.offset_m - at <= c.maneuver_m && j.branches.first { $0.continuation }.map { abs($0.turn_angle_deg) >= c.minTurn_deg } == true }),
           let b = j.branches.first(where: { $0.continuation }) {
            s.maneuver = ManeuverAhead(distance_m: j.offset_m - at, turn_angle_deg: b.turn_angle_deg, road: b.road, control: j.control,
                                       lane_indices: b.lane_indices, probability: b.probability)
        }
        return s
    }
}

extension HorizonRoute {
    /// The route as horizon input; nil for a route without `edge_ids` (route.md before 1.6).
    public init?(_ r: Route) {
        guard let e = r.edge_ids, !e.isEmpty else { return nil }
        self.init(edges: e, start_offset_m: r.start_offset_m ?? 0)
    }
}
