// Request / response types, one-to-one with docs/interfaces/route.md (v1.9).
import Foundation

public struct Coordinate: Codable, Equatable {
    public var lat: Double, lon: Double
    public var heading_deg: Double?
    public var name: String?  // waypoints only: shown in "Stop 1 ahead: <name>" (LB-051); echoed as waypoint_label
    public var number: Int?   // waypoints only: the stop's number in the whole trip (>= 1), default its 1-based position here; a reroute sends the original one (#121)
    public init(lat: Double, lon: Double, heading_deg: Double? = nil, name: String? = nil, number: Int? = nil) {
        self.lat = lat; self.lon = lon; self.heading_deg = heading_deg; self.name = name; self.number = number
    }
}

public struct Vehicle: Codable {
    public var height_m, width_m, length_m, weight_kg, axle_load_kg: Double?
    public var axles: Int?  // axle count, for `axles>N` conditions (LB-025)
    public var hgv, articulated, hazmat: Bool?
    public init(height_m: Double? = nil, width_m: Double? = nil, length_m: Double? = nil, weight_kg: Double? = nil, hgv: Bool? = nil, axles: Int? = nil) {
        self.axles = axles
        self.height_m = height_m; self.width_m = width_m; self.length_m = length_m; self.weight_kg = weight_kg; self.hgv = hgv
    }
}

public struct RouteOptions: Codable {
    public var avoid_tolls, avoid_highways, avoid_ferries: Bool?
    public var cost_model, units, language: String?
    public var alternatives: Int?  // 0-3 alternatives besides the best route (LB-050)
    /// Turn and intersection costs (route.md 1.9, LB-197): default true (#198); false gives the node-based speed-limit search.
    public var intersection_costs: Bool?
    public var lane_corridors: Bool? = nil  // route.md 1.10: fill route.lane_corridors (LB-066)
    /// ND-6 (route.md 1.16): calmer route for a Beginner: `routes` holds the calm route first, then the fastest (CalmRoutes.swift). Ignored with waypoints and heavy trucks.
    public var calm: Bool? = nil
    /// "Avoid hard lefts", any driver: fewer left turns onto or across big roads where the map shows no light (HardLefts.swift). Ignored for heavy trucks.
    public var no_hard_lefts: Bool? = nil
    /// Beside a wide two-way road, arrive from the direction that has the destination on the driver's side, when that costs little (CurbSide.swift).
    public var arrive_curb_side: Bool? = nil
    /// The way the driver usually leaves the junctions they know, context -> choice (UsualWays.swift). nil: none. Ignored with `calm`, `no_hard_lefts` and heavy trucks.
    public var usual: [String: String]? = nil
    public init(avoid_tolls: Bool? = nil, avoid_highways: Bool? = nil, avoid_ferries: Bool? = nil, cost_model: String? = nil, units: String? = nil, language: String? = nil,
                alternatives: Int? = nil, intersection_costs: Bool? = nil) {
        self.avoid_tolls = avoid_tolls; self.avoid_highways = avoid_highways; self.avoid_ferries = avoid_ferries
        self.cost_model = cost_model; self.units = units; self.language = language; self.alternatives = alternatives
        self.intersection_costs = intersection_costs
    }
}

public struct RouteRequest: Codable {
    public var origin: Coordinate, destination: Coordinate
    public var departure_time: String?
    /// Direction of travel at the origin, degrees clockwise from true north (0-360); see StartHeading.swift. `origin.heading_deg` is an alias.
    public var start_heading_deg: Double?
    public var vehicle: Vehicle?
    public var options: RouteOptions?
    /// Stops to pass through in order, between origin and destination (LB-051, see Waypoints.swift).
    public var waypoints: [Coordinate]?
    /// Live speeds and closures for this request only (LB-199, Traffic.swift, docs/interfaces/traffic.md). nil: typical speeds.
    public var traffic: TrafficOverlay? = nil
    public init(origin: Coordinate, destination: Coordinate) { self.origin = origin; self.destination = destination }
}

public struct LineString: Codable { public var type = "LineString"; public var coordinates: [[Double]] }

public struct Maneuver: Codable {
    public var type: String
    public var modifier: String?
    public var location: Coordinate
    public var geometry_index: Int
    public var bearing_before_deg: Double, bearing_after_deg: Double
    public var distance_m: Double, duration_s: Double
    public var street_name: String, ref: String, destination: String, destination_ref: String, exit_ref: String
    public var roundabout_exit: Int?
    public var instruction: String
    public var road: String               // display name of the road taken, e.g. "I-40 E" (route.md 1.1)
    public var distance_before_m: Double  // from the previous maneuver to this one
    public var lane_guidance: LaneGuidance?  // null when the approach has no usable turn:lanes (LB-029)
    /// route.md 1.17: the side to turn from where there are no turn:lanes, and the side to move to after this turn when the next comes at once.
    public var lane_advice: LaneAdvice? = nil
    public var lane_after: String? = nil
    /// `arrive_waypoint` only (#121): which stop this is. `waypoint_index` is the 0-based position in the request's `waypoints`,
    /// `waypoint_number` the stop's number in the trip (the request's `number`, default index + 1), `waypoint_label` its `name`.
    public var waypoint_index: Int? = nil
    public var waypoint_number: Int? = nil
    public var waypoint_label: String? = nil
    /// ND-5: what makes this maneuver hard for a new driver, from `left_across_traffic`, `merge`, `large_intersection` (CalmRoutes.swift). nil: none, or the route was made without turn costs.
    public var hard: [String]? = nil
}

public struct Warning: Codable {
    public var code: String, message: String
    public var location: Coordinate?
    public var maneuver_index: Int?
    public var osm_way_id: UInt64?
}

public struct Route: Codable {
    public var distance_m: Double, duration_s: Double
    public var geometry: LineString
    public var snapped_origin: Coordinate, snapped_destination: Coordinate
    public var maneuvers: [Maneuver]
    public var warnings: [Warning]
    public var legs: [RouteLeg]? = nil  // only when the request has waypoints (LB-051)
    public var speed_limits: [SpeedLimit]? = nil   // route.md 1.2: posted limits along the route
    public var road_features: [RoadFeature]? = nil // route.md 1.2: signs, signals, hazards, vehicle limits
    public var edge_ids: [Int]? = nil              // route.md 1.6: graph edges driven, in order (LB-047)
    public var start_offset_m: Double? = nil       // route.md 1.6: where the route starts on edge_ids[0]
    public var lane_moments: [LaneMoment]? = nil   // route.md 1.8: where to be in which lane before exits and forks (LB-067)
    public var lane_corridors: [LaneCorridor]? = nil  // route.md 1.10: lane geometry near lane moments, with options.lane_corridors (LB-066)
    public var lane_traps: [LaneTrap]? = nil          // route.md 1.17: lanes that leave or end while the route goes straight on
    public var tolls: RouteTolls? = nil               // route.md 1.13: toll stretches (NAV-12); [] segments = toll-free, nil = engine older than 1.13
    public var hard_turns: [HardTurn]? = nil          // ND-5: left turns across traffic, merges and large intersections on the route (CalmRoutes.swift); nil: made without turn costs
    public var tradeoff: CalmTradeoff? = nil          // ND-6: with options.calm, on the first route: what the calmer choice costs and saves
    public var unlit_lefts: [UnlitLeft]? = nil  // with options.no_hard_lefts: hard lefts left on this route (HardLefts.swift)
    public var lefts: LeftsTradeoff? = nil      // with options.no_hard_lefts, on the first route: what the option did
    public var curb: CurbArrival? = nil         // with options.arrive_curb_side: the end was changed to arrive on the destination's side
    public var usual: UsualTradeoff? = nil     // with options.usual, on the first route when it is the usual way and not the fastest
    public var traffic: RouteTraffic? = nil           // LB-199: the live-traffic delay in duration_s, only when request.traffic was applied
}

/// One stretch between two stops; `arrive_maneuver_index` is the `arrive_waypoint` (or final `arrive`) maneuver that ends it.
public struct RouteLeg: Codable, Equatable {
    public var distance_m: Double, duration_s: Double, arrive_maneuver_index: Int
    /// The stop that ends this leg (not on the last leg), as on its `arrive_waypoint` maneuver (#121).
    public var waypoint_index: Int? = nil, waypoint_number: Int? = nil, waypoint_label: String? = nil
    /// Not part of the response: where the leg's search started, and its part of the route's `edge_ids` (SearchFloor.swift).
    var from: Coordinate? = nil, edges: Range<Int>? = nil
    enum CodingKeys: String, CodingKey { case distance_m, duration_s, arrive_maneuver_index, waypoint_index, waypoint_number, waypoint_label }
}

public struct Blocking: Codable { public var osm_way_id: UInt64, limit: String, value: Double, vehicle_value: Double?; public var location: Coordinate? = nil }

public struct RouteError: Codable, Error { public var code: String, message: String; public var blocking: [Blocking]? }

public struct GraphInfo: Codable { public var region: String, osm_timestamp: String, built_at: String }

public struct Meta: Codable {
    public var engine_version = "0.1.0"
    public var graph: GraphInfo
    public var cost_model = "base"
    public var intersection_costs: Bool? = nil  // route.md 1.9: true when turn and intersection costs were applied
    public var traffic: String? = nil  // LB-199: "live", "stale" or "ignored" when the request carried a traffic overlay
    public var compute_ms: Double
}

public struct RouteResponse: Codable {
    public var status: String
    public var route: Route?
    public var error: RouteError?
    public var meta: Meta
    public var routes: [Route]?  // with options.alternatives > 0: the best route (= route), then the alternatives (LB-050)
}
