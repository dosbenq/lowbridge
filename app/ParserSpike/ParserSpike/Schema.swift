import FoundationModels

// Guided-generation types for docs/interfaces/trip_request.md v1.0 (TripRequest and TripEdit).
//
// Design (v2, after the first device run): the on-device model fills every property it is given, so a
// schema full of optional fields produced invented values. Here, absence is an explicit case or a zero
// ("notSaid", `false`, 0), places and times are small enums with associated values, categories are a
// real enum, and a clock time is hour 1-12 + minute + AM/PM (mapped to "HH:MM" in Swift). Everything is
// mapped back to the trip_request.md JSON in `JSONOut`. The request can be generated in one shot or in
// three small passes (route, times, options); see Runner.swift.

@Generable enum GCategory: String {
    case fuel, ev_charging, coffee, pharmacy, restaurant, fast_food, pizza, bakery
    case ice_cream, grocery, convenience, restroom, bank, hospital, car_wash, atm, parking, hotel
}

@Generable(description: "A place the driver names: a specific named place or town (or the words home or work), a chain brand, or a generic kind of place.")
enum GPlaceRef {
    case named(String)
    case brand(String)
    case category(GCategory)
}

@Generable(description: "Where the trip starts.")
enum GStart {
    case currentLocation
    case named(String)
}

@Generable struct GStopRef {
    @Guide(description: "The place to stop at, copied as heard.")
    var place: GPlaceRef
    @Guide(description: "true only if the stop is near the destination (near there, near the stadium) rather than along the way.")
    var nearDestination: Bool
    @Guide(description: "true only if the driver says the stop comes before the destination or event.")
    var beforeDestination: Bool
    @Guide(description: "A search distance in miles the driver gave (within 3 miles), otherwise 0.", .range(0...100))
    var withinMiles: Double
}

@Generable struct GClock {
    @Guide(.range(1...12)) var hour: Int
    @Guide(.range(0...59)) var minute: Int
    @Guide(description: "true for PM, false for AM. Noon is 12 PM, midnight is 12 AM.")
    var isPM: Bool
}

@Generable struct GMinutes {
    @Guide(.range(1...1440)) var minutes: Int
}

@Generable enum GWhen {
    case notSaid
    case clock(GClock)
    case inMinutes(GMinutes)
}

@Generable enum GVehicleType: String { case none, car, van, truck, rv }

@Generable struct GVehicleSpec {
    @Guide(description: "none if no vehicle type was said.") var type: GVehicleType
    @Guide(description: "Height in feet, 12 foot 6 is 12.5; 0 if not said.", .range(0...20)) var heightFt: Double
    @Guide(description: "Length in feet; 0 if not said.", .range(0...100)) var lengthFt: Double
    @Guide(description: "Weight in pounds; 0 if not said.", .range(0...200000)) var weightLb: Double
}

@Generable enum GAvoid: String { case tolls, highways, ferries }

// MARK: request passes

@Generable struct GRoutePass {
    @Guide(description: "Where the trip ends.") var destination: GPlaceRef
    var startsFrom: GStart
    @Guide(description: "Extra places to visit between start and destination, in spoken order. Empty if none.", .maximumCount(4))
    var stops: [GStopRef]
    @Guide(description: "true only if the driver says to visit the stops in the spoken order (first, then, in that order).")
    var visitInSpokenOrder: Bool
}

@Generable struct GTimePass {
    @Guide(description: "A deadline at the destination (be there by, arrive by, in N minutes).") var arrive: GWhen
    @Guide(description: "When to leave (leave at, leave in N minutes). notSaid means leave now.") var depart: GWhen
    @Guide(description: "true only if the driver says tomorrow.") var tomorrow: Bool
}

@Generable struct GOptionsPass {
    var avoidTolls: Bool
    var avoidHighways: Bool
    var avoidFerries: Bool
    @Guide(description: "The driver's stated remaining range in miles; 0 if not said.", .range(0...1000))
    var rangeMiles: Double
    var vehicle: GVehicleSpec
}

@Generable struct GOneShot {
    var route: GRoutePass
    var times: GTimePass
    var options: GOptionsPass
}

// MARK: edit

@Generable enum GTimeEdit {
    case unchanged
    case remove
    case clock(GClock)
    case inMinutes(GMinutes)
}
@Generable enum GDestEdit { case unchanged; case changeTo(GPlaceRef) }
@Generable enum GStartEdit { case unchanged; case currentLocation; case named(String) }
@Generable enum GDayEdit: String { case unchanged, today, tomorrow }
@Generable enum GOrderEdit: String { case unchanged, spokenOrder, anyOrder }
@Generable struct GMiles { @Guide(.range(1...1000)) var miles: Double }
@Generable enum GRangeEdit { case unchanged; case remove; case set(GMiles) }
@Generable enum GVehicleEdit { case unchanged; case remove; case set(GVehicleSpec) }

@Generable struct GEditPass {
    var destination: GDestEdit
    var start: GStartEdit
    @Guide(description: "0-based numbers of the previous stops to remove. Empty if none.", .maximumCount(4))
    var removeStops: [Int]
    @Guide(description: "New stops to add. Empty if none.", .maximumCount(4))
    var addStops: [GStopRef]
    var arrive: GTimeEdit
    var depart: GTimeEdit
    var day: GDayEdit
    var range: GRangeEdit
    var order: GOrderEdit
    @Guide(.maximumCount(3)) var addAvoid: [GAvoid]
    @Guide(.maximumCount(3)) var removeAvoid: [GAvoid]
    var vehicle: GVehicleEdit
}

// MARK: JSON (score.py input format; absent fields are omitted, which the scorer treats as not said)

enum JSONOut {
    private static func put(_ d: inout [String: Any], _ k: String, _ v: Any?) { if let v { d[k] = v } }

    static func place(_ p: GPlaceRef) -> [String: Any] {
        switch p {
        case .named(let s): return ["query": s, "kind": "place"]
        case .brand(let s): return ["query": s, "kind": "brand"]
        case .category(let c): return ["query": c.rawValue, "kind": "category"]
        }
    }
    static func stop(_ s: GStopRef) -> [String: Any] {
        var d = place(s.place)
        d["where"] = s.nearDestination ? "near_destination" : "on_the_way"
        if s.beforeDestination { d["before"] = "destination" }
        if s.withinMiles > 0 { d["within_mi"] = s.withinMiles }
        return d
    }
    static func hhmm(_ c: GClock) -> String {
        let h = (c.hour % 12) + (c.isPM ? 12 : 0)
        return String(format: "%02d:%02d", h, c.minute)
    }
    static func vehicle(_ v: GVehicleSpec) -> [String: Any]? {
        var d: [String: Any] = [:]
        if v.type != .none { d["type"] = v.type.rawValue }
        if v.heightFt > 0 { d["height_ft"] = v.heightFt }
        if v.lengthFt > 0 { d["length_ft"] = v.lengthFt }
        if v.weightLb > 0 { d["weight_lb"] = v.weightLb }
        return d.isEmpty ? nil : d
    }

    static func request(route r: GRoutePass, times t: GTimePass?, options o: GOptionsPass?) -> [String: Any] {
        var d: [String: Any] = [
            "destination": place(r.destination), "stops": r.stops.map(stop),
            "order": r.visitInSpokenOrder ? "given" : "best", "avoid": [String](), "day": "today",
        ]
        if case .named(let s) = r.startsFrom { d["origin"] = ["query": s, "kind": "place"] }
        if let t {
            if t.tomorrow { d["day"] = "tomorrow" }
            switch t.arrive {
            case .clock(let c): d["arrive_by"] = hhmm(c)
            case .inMinutes(let m): d["arrive_in_min"] = m.minutes
            case .notSaid: break
            }
            switch t.depart {
            case .clock(let c): d["depart_at"] = hhmm(c)
            case .inMinutes(let m): d["depart_in_min"] = m.minutes
            case .notSaid: break
            }
        }
        if let o {
            var avoid: [String] = []
            if o.avoidTolls { avoid.append("tolls") }
            if o.avoidHighways { avoid.append("highways") }
            if o.avoidFerries { avoid.append("ferries") }
            d["avoid"] = avoid
            if o.rangeMiles > 0 { d["fuel_range_mi"] = o.rangeMiles }
            put(&d, "vehicle", vehicle(o.vehicle))
        }
        return d
    }

    /// `context` is the previous request (as JSON); a "remove time" edit clears whichever of the pair is set.
    static func edit(_ e: GEditPass, context: [String: Any]) -> [String: Any] {
        var d: [String: Any] = [
            "remove_stops": e.removeStops, "add_stops": e.addStops.map(stop),
            "add_avoid": e.addAvoid.map(\.rawValue), "remove_avoid": e.removeAvoid.map(\.rawValue),
        ]
        var clear: [String] = []
        if case .changeTo(let p) = e.destination { d["destination"] = place(p) }
        switch e.start {
        case .named(let s): d["origin"] = ["query": s, "kind": "place"]
        case .currentLocation: clear.append("origin")
        case .unchanged: break
        }
        func time(_ w: GTimeEdit, clockKey: String, minKey: String) {
            switch w {
            case .clock(let c): d[clockKey] = hhmm(c)
            case .inMinutes(let m): d[minKey] = m.minutes
            case .remove: clear.append(context[minKey] != nil && context[clockKey] == nil ? minKey : clockKey)
            case .unchanged: break
            }
        }
        time(e.arrive, clockKey: "arrive_by", minKey: "arrive_in_min")
        time(e.depart, clockKey: "depart_at", minKey: "depart_in_min")
        if e.day != .unchanged { d["day"] = e.day.rawValue }
        switch e.range {
        case .set(let m): d["fuel_range_mi"] = m.miles
        case .remove: clear.append("fuel_range_mi")
        case .unchanged: break
        }
        switch e.order {
        case .spokenOrder: d["order"] = "given"
        case .anyOrder: d["order"] = "best"
        case .unchanged: break
        }
        switch e.vehicle {
        case .set(let v): put(&d, "vehicle", vehicle(v))
        case .remove: clear.append("vehicle")
        case .unchanged: break
        }
        d["clear"] = clear
        return d
    }
}
