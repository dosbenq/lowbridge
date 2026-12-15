// The solver's output (docs/interfaces/trip_plan.md v1.0). Codable; every field is written (null included) so the JSON shape is fixed.
import Foundation
import LowbridgeEngine

public enum PlanStatus: String, Codable { case ok, conflict, needs_input }

/// How a spoken name became a place.
public enum MatchKind: String, Codable {
    case exact           // the search's own match for the spoken words, name equal to them (after folding)
    case fuzzy           // found through a respelled, joined or shortened query, or a name that differs from the words
    case category        // nearest place of a stop category (destination) or the best one along the route (stop)
    case brand           // a chain: the best branch near the origin (destination) or along the route (stop)
    case saved           // a saved place ("home") from SolveContext.savedPlaces
    case current_location
}

public struct ResolvedPlace: Codable, Equatable {
    /// The words as spoken (TripPlace.query / TripStop.query), so the card can show "South Point Mall -> The Streets at Southpoint".
    public var query: String
    public var kind: PlaceKind
    public var match: MatchKind
    public var name: String
    public var context: String
    public var lat: Double, lon: Double
    public var osm: String?
    /// Name similarity 0..1 of the spoken words and the matched name (1 for categories, saved places and the current location).
    public var similarity: Double
    public var category: String?
}

public struct PlannedStop: Codable, Equatable {
    /// Index of this stop in the request's `stops` (what a TripEdit's `remove_stops` refers to).
    public var request_index: Int
    public var place: ResolvedPlace
    public var `where`: StopWhere
    /// Clock minutes this stop adds to the route it was searched on (on_the_way stops only; AlongRouteStop.detour_real_min, without avoid penalties).
    public var detour_min: Double?
    /// Miles driven from the origin to this stop in the plan's order.
    public var miles_from_origin: Double
    public var is_fuel: Bool
}

public struct PlanLeg: Codable, Equatable {
    public var from: String, to: String
    public var distance_m: Double, duration_s: Double
    /// Local "HH:MM" this leg starts and ends (after the dwell at the stop that starts it).
    public var depart: String, arrive: String
}

public struct PlanTotal: Codable, Equatable {
    public var distance_m: Double, duration_s: Double
    /// Time spent at stops: SolverConfig.dwellMin per stop.
    public var dwell_s: Double
    public var distance_mi: Double, minutes: Int
}

public enum DeadlineStatus: String, Codable { case on_time, tight, late }

public struct PlanDeadline: Codable, Equatable {
    public var arrive_by: String          // local "HH:MM"
    public var arrive_by_iso: String
    public var buffer_min: Int
    /// Deadline minus arrival, minutes (negative: late).
    public var spare_min: Int
    public var status: DeadlineStatus
}

public enum FuelStatus: String, Codable {
    case ok                // the fuel stop is within the safe share of the range
    case not_needed        // no fuel stop and the whole trip is within the safe share
    case fuel_stop_needed  // no fuel stop asked for and the trip is longer than the safe share
    case unreachable       // a fuel stop was asked for and none fits within the safe share
}

public struct PlanFuel: Codable, Equatable {
    public var range_mi: Double
    public var safe_share: Double
    public var safe_range_mi: Double
    /// Miles from the origin to the fuel stop in the plan's order (nil without one).
    public var miles_to_fuel: Double?
    public var trip_mi: Double
    public var status: FuelStatus
}

public enum ConflictCode: String, Codable {
    case no_origin, no_destination, place_not_found, saved_place_missing, no_route
    case stop_not_found, stop_too_far, stop_unsupported
    case fuel_unreachable, range_short
    case deadline_missed, deadline_tight, deadline_passed
    case invalid_request
}

public enum OptionCode: String, Codable {
    case drop_stop        // edit: remove_stops [i]
    case leave_earlier    // edit: depart_at
    case new_deadline     // edit: arrive_by / arrive_in_min = what can be made
    case use_stop         // a farther candidate for the stop (not expressible as a TripEdit; `candidate` names it)
    case add_fuel_stop    // edit: add_stops [fuel]
    case fuel_first       // edit: order best (the given order puts the fuel stop too late)
}

public struct PlanOption: Codable, Equatable {
    public var code: OptionCode
    public var message: String
    /// The follow-up that applies this option, when it is one (the app applies it with TripRequest.apply and solves again).
    public var edit: TripEdit?
    public var candidate: ResolvedPlace?
    /// Arrival ("HH:MM") and spare minutes with this option, when the solver checked it.
    public var arrive: String?
    public var spare_min: Int?
}

public struct PlanConflict: Codable, Equatable {
    public var code: ConflictCode
    public var message: String
    public var stop_index: Int?
    /// One or two ways out, best first (may be empty when only the driver can fix it, e.g. a name search found nothing).
    public var options: [PlanOption]
}

public struct PlanTiming: Codable, Equatable {
    public var resolve_ms = 0.0, stops_ms = 0.0, order_ms = 0.0, check_ms = 0.0, total_ms = 0.0
    /// Engine route calls made (matrix legs, final route, option checks).
    public var routes = 0
}

public struct Plan: Codable {
    public var status: PlanStatus
    /// The request that was solved (canonical form).
    public var request: TripRequest
    public var origin: ResolvedPlace?
    public var destination: ResolvedPlace?
    /// Stops in visiting order.
    public var stops: [PlannedStop]
    public var legs: [PlanLeg]
    public var total: PlanTotal?
    public var day: TripDay
    public var depart: String?, depart_iso: String?
    public var arrive: String?, arrive_iso: String?
    public var deadline: PlanDeadline?
    public var fuel: PlanFuel?
    public var conflicts: [PlanConflict]
    /// Short facts the card or read-back may mention ("leaving now: 17:15 has passed").
    public var notes: [String]
    /// The engine request of the final route (waypoints in plan order, avoid options, vehicle, departure): what navigation starts with.
    public var route_request: RouteRequest?
    public var timing: PlanTiming
}
