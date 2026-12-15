import FoundationModels

// Guided-generation types mirroring docs/interfaces/trip_request.md v1.0 (TripRequest and TripEdit).
// Property names are the JSON field names; `where_` is written as "where" (a Swift keyword).

@Generable enum GKind: String { case place, category, brand }
@Generable enum GWhere: String { case on_the_way, near_destination }
@Generable enum GBefore: String { case destination }
@Generable enum GDay: String { case today, tomorrow }
@Generable enum GOrder: String { case best, given }
@Generable enum GAvoid: String { case tolls, highways, ferries }
@Generable enum GVehicleType: String { case car, van, truck, rv }
@Generable enum GClear: String {
    case arrive_by, arrive_in_min, depart_at, depart_in_min, fuel_range_mi, vehicle, origin
}

@Generable
struct GPlace {
    @Guide(description: "The name as spoken, fillers and a leading 'a', 'the' or 'my' dropped, copied as heard and never corrected. A category kind uses a category id.")
    var query: String
    @Guide(description: "place: a named place. category: a kind of place (query is a category id). brand: a chain such as Starbucks.")
    var kind: GKind
}

@Generable
struct GStop {
    @Guide(description: "place: a named place. category: a kind of place (query is a category id). brand: a chain such as Starbucks.")
    var kind: GKind
    @Guide(description: "For category: exactly one of fuel, ev_charging, coffee, pharmacy, restaurant, fast_food, pizza, bakery, ice_cream, grocery, convenience, restroom, bank, hospital, car_wash, atm, parking, hotel. Otherwise the name as spoken.")
    var query: String
    @Guide(description: "on_the_way unless the driver wants it near the destination.")
    var where_: GWhere
    @Guide(description: "destination only if the driver explicitly says this stop comes before the destination or event; otherwise null.")
    var before: GBefore?
    @Guide(description: "A distance in miles the driver put on the search, else null.")
    var within_mi: Double?
}

@Generable
struct GVehicle {
    var type: GVehicleType?
    @Guide(description: "Height in feet as spoken; 12 foot 6 is 12.5.")
    var height_ft: Double?
    var length_ft: Double?
    var weight_lb: Double?
}

@Generable
struct GTripRequest {
    @Guide(description: "Where the trip ends. null only if no destination was said.")
    var destination: GPlace?
    @Guide(description: "Only when the driver names a start; null means the current location.")
    var origin: GPlace?
    @Guide(description: "Places to visit between origin and destination, in spoken order.", .maximumCount(4))
    var stops: [GStop]
    @Guide(description: "Deadline at the destination, 24-hour HH:MM, e.g. 20:00. null if not said.")
    var arrive_by: String?
    @Guide(description: "Deadline relative to now, whole minutes.", .range(1...1440))
    var arrive_in_min: Int?
    @Guide(description: "Leave time, 24-hour HH:MM. null means leave now.")
    var depart_at: String?
    @Guide(description: "Leave time relative to now, whole minutes.", .range(1...1440))
    var depart_in_min: Int?
    @Guide(description: "The day the times refer to.")
    var day: GDay
    @Guide(description: "The driver's stated remaining range in miles.", .range(1...1000))
    var fuel_range_mi: Double?
    @Guide(description: "given only if the driver wants the stops visited in the spoken order; otherwise best.")
    var order: GOrder
    @Guide(description: "Only the road types the driver wants to avoid. A negated avoid is not listed.", .maximumCount(3))
    var avoid: [GAvoid]
    @Guide(description: "Only when the driver described a vehicle.")
    var vehicle: GVehicle?
}

@Generable
struct GTripEdit {
    var destination: GPlace?
    var origin: GPlace?
    @Guide(description: "0-based indexes into the previous request's stops to remove.")
    var remove_stops: [Int]
    @Guide(description: "Stops to add after the remaining ones.", .maximumCount(4))
    var add_stops: [GStop]
    var arrive_by: String?
    @Guide(.range(1...1440))
    var arrive_in_min: Int?
    var depart_at: String?
    @Guide(.range(1...1440))
    var depart_in_min: Int?
    @Guide(description: "Set only if the driver changes the day.")
    var day: GDay?
    @Guide(.range(1...1000))
    var fuel_range_mi: Double?
    @Guide(description: "Set only if the driver changes the order.")
    var order: GOrder?
    var vehicle: GVehicle?
    @Guide(description: "Avoid options to add.", .maximumCount(3))
    var add_avoid: [GAvoid]
    @Guide(description: "Avoid options to remove.", .maximumCount(3))
    var remove_avoid: [GAvoid]
    @Guide(description: "Fields to forget, e.g. 'forget the time'.", .maximumCount(7))
    var clear: [GClear]
}

// MARK: JSON (score.py input format; null fields are omitted, which the scorer treats as not said)

enum JSONOut {
    static func place(_ p: GPlace?) -> Any? {
        p.map { ["query": $0.query, "kind": $0.kind.rawValue] as [String: Any] }
    }
    static func stop(_ s: GStop) -> [String: Any] {
        var d: [String: Any] = ["kind": s.kind.rawValue, "query": s.query, "where": s.where_.rawValue]
        if let b = s.before { d["before"] = b.rawValue }
        if let w = s.within_mi { d["within_mi"] = w }
        return d
    }
    static func vehicle(_ v: GVehicle?) -> Any? {
        guard let v else { return nil }
        var d: [String: Any] = [:]
        if let t = v.type { d["type"] = t.rawValue }
        if let x = v.height_ft { d["height_ft"] = x }
        if let x = v.length_ft { d["length_ft"] = x }
        if let x = v.weight_lb { d["weight_lb"] = x }
        return d
    }
    private static func put(_ d: inout [String: Any], _ k: String, _ v: Any?) { if let v { d[k] = v } }

    static func request(_ r: GTripRequest) -> [String: Any] {
        var d: [String: Any] = [
            "stops": r.stops.map(stop), "day": r.day.rawValue, "order": r.order.rawValue,
            "avoid": r.avoid.map(\.rawValue),
        ]
        put(&d, "destination", place(r.destination)); put(&d, "origin", place(r.origin))
        put(&d, "arrive_by", r.arrive_by); put(&d, "arrive_in_min", r.arrive_in_min)
        put(&d, "depart_at", r.depart_at); put(&d, "depart_in_min", r.depart_in_min)
        put(&d, "fuel_range_mi", r.fuel_range_mi); put(&d, "vehicle", vehicle(r.vehicle))
        return d
    }

    static func edit(_ e: GTripEdit) -> [String: Any] {
        var d: [String: Any] = [
            "remove_stops": e.remove_stops, "add_stops": e.add_stops.map(stop),
            "add_avoid": e.add_avoid.map(\.rawValue), "remove_avoid": e.remove_avoid.map(\.rawValue),
            "clear": e.clear.map(\.rawValue),
        ]
        put(&d, "destination", place(e.destination)); put(&d, "origin", place(e.origin))
        put(&d, "arrive_by", e.arrive_by); put(&d, "arrive_in_min", e.arrive_in_min)
        put(&d, "depart_at", e.depart_at); put(&d, "depart_in_min", e.depart_in_min)
        put(&d, "day", e.day?.rawValue); put(&d, "fuel_range_mi", e.fuel_range_mi)
        put(&d, "order", e.order?.rawValue); put(&d, "vehicle", vehicle(e.vehicle))
        return d
    }
}
