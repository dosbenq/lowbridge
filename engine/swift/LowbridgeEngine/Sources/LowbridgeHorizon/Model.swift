// Electronic horizon types and messages (docs/interfaces/horizon.md v1.0). The JSON is the contract; these
// types mirror it field for field (snake_case). Optional fields that are nil are left out, which the spec allows.
import Foundation
import LowbridgeEngine

public let horizonVersion = "1.1"

public struct HorizonConfig: Codable, Equatable {
    public var ahead_m = 2000.0, trailing_m = 100.0, sub_path_m = 500.0, min_probability = 0.10
    public var max_depth = 2
    public init(ahead_m: Double = 2000, trailing_m: Double = 100, sub_path_m: Double = 500, min_probability: Double = 0.10, max_depth: Int = 2) {
        self.ahead_m = ahead_m; self.trailing_m = trailing_m; self.sub_path_m = sub_path_m
        self.min_probability = min_probability; self.max_depth = max_depth
    }
}

public struct HorizonGraphInfo: Codable, Equatable { public var region, osm_timestamp, built_at: String }

public struct HorizonMeta: Codable, Equatable {
    public var graph: HorizonGraphInfo
    public var country: String, driving_side: String, units: String, mode: String
    public var config: HorizonConfig
}

public struct HorizonEdge: Codable, Equatable {
    public var edge: Int, osm_way_id: UInt64, start_m: Double, length_m: Double
}

public struct HorizonBranch: Codable, Equatable {
    public var continuation: Bool
    public var path_id: UInt32?
    public var edge: Int, osm_way_id: UInt64
    public var turn_angle_deg: Double, probability: Double
    public var allowed: Bool
    public var road_class: String, road: String
    public var lane_indices: [Int]?
    public var on_route: Bool
}

public struct HorizonApproachLanes: Codable, Equatable { public var lanes: [[String]]; public var starts_at_m: Double }

public struct HorizonJunction: Codable, Equatable {
    public var offset_m: Double
    public var node: Int
    public var osm_node_id: UInt64?
    public var control: String?
    public var approach_lanes: HorizonApproachLanes?
    public var branches: [HorizonBranch]
}

/// A profile spot: at `at_m`, and for a spot with an extent, up to `span_end`.
public protocol ProfileSpot: Codable, Equatable { var at_m: Double { get set }; var span_end: Double { get } }
extension ProfileSpot { public var span_end: Double { at_m } }

public struct RoadSpot: ProfileSpot {
    public var at_m: Double
    public var road_class: String, name: String, ref: String, road: String
    public var link, roundabout, tunnel, bridge, toll: Bool
}
/// `speed_limit` (step): the route.md `speed_limits` entry as a spot. `value` nil: no posted limit. `limit_mps` is `value` in m/s.
public struct SpeedSpot: ProfileSpot {
    public var at_m: Double
    public var value: Int?, unit: String?, limit_mps: Double?, source: String?
    public var conditions: [SpeedCondition] = []
}
public struct LanesSpot: ProfileSpot { public var at_m: Double; public var count: Int? }
public struct LaneChangeSpot: ProfileSpot { public var at_m: Double; public var change: String; public var side: String?; public var from: Int, to: Int }
public struct CurvatureSpot: ProfileSpot { public var at_m: Double; public var curvature_1pm: Double? }
public struct GradientSpot: ProfileSpot { public var at_m: Double; public var gradient_pct: Double? }
/// `curve` (spot, derived from `curvature`): a run of one sign with a radius of at most 300 m, at least 20 m long.
public struct CurveSpot: ProfileSpot {
    public var at_m: Double, length_m: Double
    public var direction: String, radius_m: Double, apex_at_m: Double, advisory_mps: Double
    public var span_end: Double { at_m + length_m }
}
public struct HorizonCoordinate: Codable, Equatable { public var lat: Double, lon: Double; public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon } }
/// `road_feature` (spot): route.md `road_features` entry (point features only; vehicle limits are `restriction`).
public struct FeatureSpot: ProfileSpot {
    public var at_m: Double, length_m: Double
    public var type: String, applies_to: String, detail: String
    public var location: HorizonCoordinate
    public var osm_way_id: UInt64
}
public struct RestrictionSpot: ProfileSpot {
    public var at_m: Double, length_m: Double
    public var type: String, value: Double, unit: String
    public var blocks_vehicle: Bool?
    public var osm_way_id: UInt64
    public var span_end: Double { at_m + length_m }
}

/// A profile (`kind` set) or the part appended by `extend` (`kind` nil).
public struct Profile<S: ProfileSpot>: Codable, Equatable {
    public var kind: String?
    public var to_m: Double, spots: [S]
    mutating func append(_ x: Profile<S>?) { if let x { to_m = x.to_m; spots += x.spots } }
    /// Drop what lies before `cut` (dm): a step or linear profile keeps its last spot at or before it, a spot profile
    /// the spots that reach past it.
    mutating func trim(_ cut: Int) {
        if kind == "spot" { spots.removeAll { Int(($0.span_end * 10).rounded()) < cut } }
        else { spots.removeFirst(max(0, (spots.lastIndex { Int(($0.at_m * 10).rounded()) <= cut } ?? 0))) }
    }
}

public struct HorizonProfiles: Codable, Equatable {
    public var speed_limit: Profile<SpeedSpot>?, road: Profile<RoadSpot>?, lanes: Profile<LanesSpot>?, lane_change: Profile<LaneChangeSpot>?
    public var curvature: Profile<CurvatureSpot>?, gradient: Profile<GradientSpot>?, curve: Profile<CurveSpot>?
    public var road_feature: Profile<FeatureSpot>?, restriction: Profile<RestrictionSpot>?

    /// Append an `extend`'s part (a profile the path does not have yet starts from it).
    mutating func append(_ x: HorizonProfiles) {
        func ap<S>(_ a: inout Profile<S>?, _ b: Profile<S>?) { if let b { a = a ?? Profile(kind: b.kind, to_m: b.to_m, spots: []); a!.append(b) } }
        ap(&speed_limit, x.speed_limit); ap(&road, x.road); ap(&lanes, x.lanes); ap(&lane_change, x.lane_change); ap(&curvature, x.curvature)
        ap(&gradient, x.gradient); ap(&curve, x.curve); ap(&road_feature, x.road_feature); ap(&restriction, x.restriction)
    }
    mutating func trim(_ cut: Int) {
        speed_limit?.trim(cut); road?.trim(cut); lanes?.trim(cut); lane_change?.trim(cut); curvature?.trim(cut)
        gradient?.trim(cut); curve?.trim(cut); road_feature?.trim(cut); restriction?.trim(cut)
    }
}

public struct HorizonPath: Codable, Equatable {
    public var id: UInt32
    public var parent_id: UInt32?, parent_offset_m: Double?
    public var probability: Double
    public var on_route: Bool
    public var route_offset_m: Double?
    public var start_m: Double, end_m: Double, end: String
    public var edges: [HorizonEdge]
    public var junctions: [HorizonJunction]
    public var profiles: HorizonProfiles
}

public struct HorizonPosition: Codable, Equatable {
    public var path_id: UInt32
    public var offset_m: Double
    public var edge: Int, edge_offset_m: Double
    public var lat: Double, lon: Double
    public var heading_deg: Double?
    public var speed_mps: Double
    public var accuracy_m: Double?, match_confidence: Double?
    public var lane_index: Int?
    public var time: String
}

public struct HorizonReset: Codable, Equatable { public var reason: String }
public struct HorizonExtend: Codable, Equatable {
    public var path_id: UInt32, end_m: Double, end: String
    public var edges: [HorizonEdge], junctions: [HorizonJunction], profiles: HorizonProfiles
}
/// `update`: either the junction form (`junction_offset_m`, `branches`) or the profile form (`profile`, `from_m`, `to_m`, `spots`:
/// replace the profile's spots in [from_m, to_m)). The provider uses the profile form for `speed_limit` only.
public struct HorizonUpdate: Codable, Equatable {
    public var path_id: UInt32
    public var junction_offset_m: Double?, branches: [HorizonBranch]?
    public var profile: String?, from_m: Double?, to_m: Double?, spots: [SpeedSpot]?
}
public struct HorizonBranchSwitch: Codable, Equatable {
    public var from_path_id: UInt32, to_path_id: UInt32, junction_offset_m: Double, reason: String
}
public struct HorizonTrim: Codable, Equatable {
    public struct Cut: Codable, Equatable { public var path_id: UInt32, start_m: Double }
    public var cuts: [Cut], removed: [UInt32]
}

/// One message: the envelope (`horizon_version`, `epoch`, `seq`, `type`) next to the body's own fields.
public struct HorizonMessage: Codable, Equatable {
    public enum Body: Equatable {
        case reset(HorizonReset), meta(HorizonMeta), path(HorizonPath), extend(HorizonExtend), update(HorizonUpdate)
        case position(HorizonPosition), branchSwitch(HorizonBranchSwitch), trim(HorizonTrim)
    }
    public var horizon_version = horizonVersion
    public var epoch: UInt32, seq: UInt64
    public var body: Body

    public init(epoch: UInt32, seq: UInt64, body: Body) { self.epoch = epoch; self.seq = seq; self.body = body }

    public var type: String {
        switch body {
        case .reset: return "reset"
        case .meta: return "meta"
        case .path: return "path"
        case .extend: return "extend"
        case .update: return "update"
        case .position: return "position"
        case .branchSwitch: return "branch_switch"
        case .trim: return "trim"
        }
    }

    enum Env: String, CodingKey { case horizon_version, epoch, seq, type, path }

    public func encode(to enc: Encoder) throws {
        var c = enc.container(keyedBy: Env.self)
        try c.encode(horizon_version, forKey: .horizon_version); try c.encode(epoch, forKey: .epoch)
        try c.encode(seq, forKey: .seq); try c.encode(type, forKey: .type)
        switch body {  // the body's fields go into the same JSON object
        case .reset(let x): try x.encode(to: enc)
        case .meta(let x): try x.encode(to: enc)
        case .path(let x): try c.encode(x, forKey: .path)
        case .extend(let x): try x.encode(to: enc)
        case .update(let x): try x.encode(to: enc)
        case .position(let x): try x.encode(to: enc)
        case .branchSwitch(let x): try x.encode(to: enc)
        case .trim(let x): try x.encode(to: enc)
        }
    }

    public init(from dec: Decoder) throws {
        let c = try dec.container(keyedBy: Env.self)
        horizon_version = try c.decode(String.self, forKey: .horizon_version)
        epoch = try c.decode(UInt32.self, forKey: .epoch); seq = try c.decode(UInt64.self, forKey: .seq)
        switch try c.decode(String.self, forKey: .type) {
        case "reset": body = .reset(try .init(from: dec))
        case "meta": body = .meta(try .init(from: dec))
        case "path": body = .path(try c.decode(HorizonPath.self, forKey: .path))
        case "extend": body = .extend(try .init(from: dec))
        case "update": body = .update(try .init(from: dec))
        case "position": body = .position(try .init(from: dec))
        case "branch_switch": body = .branchSwitch(try .init(from: dec))
        case "trim": body = .trim(try .init(from: dec))
        case let t: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown type \(t)")
        }
    }
}

/// The store's full state (horizon.md "Snapshot"): paths parents first.
public struct HorizonSnapshot: Codable, Equatable {
    public var horizon_version = horizonVersion
    public var epoch: UInt32, seq: UInt64
    public var meta: HorizonMeta?
    public var position: HorizonPosition?
    public var paths: [HorizonPath]
}
