import FoundationModels

// Guided-generation types for docs/interfaces/trip_request.md v1.0 (TripRequest and TripEdit).
//
// Design v3. The first two designs (a schema with many optional fields; then enums with associated values and
// three focused passes) both made the on-device model invent values for fields the driver never mentioned and
// never pick brand or category. This one follows what small models do better with: flat structs, descriptive
// case names, and a Bool that says whether something is mentioned as the FIRST property (guided generation
// fills properties in order), so details only matter when the Bool is true. Everything is mapped back to the
// trip_request.md JSON in `JSONOut`; clock times are hour 1-12 + minute + AM/PM, mapped to "HH:MM" in Swift.
// Two strategies use the same pieces: "flat" (one call, `GFlatRequest`) and "atomic" (one small call per
// question, see Runner.swift).

@Generable enum GCategory: String {
    case fuel, ev_charging, coffee, pharmacy, restaurant, fast_food, pizza, bakery
    case ice_cream, grocery, convenience, restroom, bank, hospital, car_wash, atm, parking, hotel
}

@Generable enum GWhatKind: String {
    case specificPlace
    case chainBrand
    case kindOfPlace
}

@Generable struct GDestination {
    @Guide(description: "The destination exactly as spoken, without filler words or a leading a/the/my. For a kind of place, the spoken words.")
    var name: String
    var kind: GWhatKind
    @Guide(description: "Only used when kind is kindOfPlace: the matching category.")
    var category: GCategory
}

@Generable struct GStart {
    @Guide(description: "true only if the driver says where to start from (from X, leaving X).")
    var mentionsStartingPoint: Bool
    @Guide(description: "The starting place as spoken; empty if none.")
    var name: String
}

@Generable struct GStop {
    @Guide(description: "The place to stop at, as spoken.")
    var name: String
    var kind: GWhatKind
    @Guide(description: "Only used when kind is kindOfPlace: the matching category.")
    var category: GCategory
    @Guide(description: "true only if the stop is near the destination (near there, near the stadium) rather than along the way.")
    var isNearDestination: Bool
    @Guide(description: "true only if the driver says the stop is before the destination or event.")
    var isBeforeDestination: Bool
    @Guide(description: "A search distance in miles the driver gave (within 3 miles), otherwise 0.", .range(0...100))
    var withinMiles: Int
}

@Generable struct GStops {
    @Guide(description: "Places to visit on the way, in spoken order. Empty if the driver names none.", .maximumCount(4))
    var stops: [GStop]
}

@Generable enum GTimeKind: String { case clockTime, minutesFromNow }

@Generable struct GTime {
    @Guide(description: "true only if the driver states this time.")
    var isMentioned: Bool
    var kind: GTimeKind
    @Guide(description: "For clockTime: hour 1 to 12.", .range(1...12)) var hour: Int
    @Guide(description: "For clockTime: minute.", .range(0...59)) var minute: Int
    @Guide(description: "For clockTime: true for PM, false for AM. Noon is 12 PM, midnight is 12 AM.") var isPM: Bool
    @Guide(description: "For minutesFromNow: the number of minutes.", .range(1...1440)) var minutes: Int
}

@Generable struct GAvoid {
    var avoidsTolls: Bool
    var avoidsHighways: Bool
    var avoidsFerries: Bool
}

@Generable struct GRange {
    @Guide(description: "true only if the driver states their remaining driving range or fuel left in miles.")
    var isMentioned: Bool
    @Guide(.range(1...1000)) var miles: Int
}

@Generable enum GVehicleType: String { case car, van, truck, rv, unspecified }

@Generable struct GVehicle {
    @Guide(description: "true only if the driver describes their vehicle (type or size).")
    var isMentioned: Bool
    var type: GVehicleType
    @Guide(description: "Height in feet, 12 foot 6 is 12.5; 0 if not said.", .range(0...20)) var heightFt: Double
    @Guide(description: "Length in feet; 0 if not said.", .range(0...100)) var lengthFt: Double
    @Guide(description: "Weight in pounds; 0 if not said.", .range(0...200000)) var weightLb: Double
}

@Generable struct GOrder {
    @Guide(description: "true only if the driver says to visit the stops in the order spoken (first this, then that; in that order).")
    var inSpokenOrder: Bool
}

@Generable enum GYN: String { case no, yes }
@Generable struct GYesNo {
    var answer: GYN
}
@Generable struct GName {
    @Guide(description: "A place name exactly as spoken.") var name: String
}
@Generable struct GMilesAnswer {
    @Guide(description: "Miles.", .range(1...1000)) var miles: Int
}

@Generable struct GDay {
    var saysTomorrow: Bool
}

/// The whole request in one call (strategy "flat").
@Generable struct GFlatRequest {
    var destination: GDestination
    var start: GStart
    var stops: GStops
    var order: GOrder
    var arrive: GTime
    var depart: GTime
    var day: GDay
    var avoid: GAvoid
    var range: GRange
    var vehicle: GVehicle
}

// MARK: edit pieces (strategy "atomic" asks one question each; "flat" asks all at once)

@Generable struct GDestinationEdit {
    @Guide(description: "true only if the driver gives a new destination.") var changesDestination: Bool
    var destination: GDestination
}
@Generable struct GRemoveStops {
    @Guide(description: "0-based numbers of the previous stops the driver wants removed. Empty if none.", .maximumCount(4))
    var removedStopNumbers: [Int]
}
@Generable struct GTimeEdit {
    @Guide(description: "true only if the driver sets a new time.") var setsNewTime: Bool
    @Guide(description: "true only if the driver drops this time (forget the time, I don't care when).") var removesTime: Bool
    var time: GTime
}
@Generable struct GAvoidEdit {
    var addsTolls: Bool, addsHighways: Bool, addsFerries: Bool
    @Guide(description: "true if the driver says an avoid is fine now or no longer needed.") var removesTolls: Bool
    var removesHighways: Bool, removesFerries: Bool
}
@Generable struct GRangeEdit {
    var setsNewRange: Bool
    @Guide(.range(1...1000)) var miles: Int
}

@Generable struct GFlatEdit {
    var destination: GDestinationEdit
    var removed: GRemoveStops
    var added: GStops
    var arrive: GTimeEdit
    var depart: GTimeEdit
    var avoid: GAvoidEdit
    var range: GRangeEdit
}

// MARK: JSON (score.py input format; absent fields are omitted, which the scorer treats as not said)

enum JSONOut {
    private static func put(_ d: inout [String: Any], _ k: String, _ v: Any?) { if let v { d[k] = v } }

    /// Spoken words for a category (the "Spoken words" column of trip_request.md) used only to repair a
    /// kindOfPlace answer whose category enum disagrees with the words; the model's category wins otherwise.
    static func place(name: String, kind: GWhatKind, category: GCategory) -> [String: Any] {
        switch kind {
        case .specificPlace: return ["query": name, "kind": "place"]
        case .chainBrand: return ["query": name, "kind": "brand"]
        case .kindOfPlace: return ["query": category.rawValue, "kind": "category"]
        }
    }
    static func destination(_ g: GDestination) -> [String: Any] { place(name: g.name, kind: g.kind, category: g.category) }
    static func stop(_ s: GStop) -> [String: Any] {
        var d = place(name: s.name, kind: s.kind, category: s.category)
        d["where"] = s.isNearDestination ? "near_destination" : "on_the_way"
        if s.isBeforeDestination { d["before"] = "destination" }
        if s.withinMiles > 0 { d["within_mi"] = s.withinMiles }
        return d
    }
    static func hhmm(_ t: GTime) -> String {
        String(format: "%02d:%02d", (t.hour % 12) + (t.isPM ? 12 : 0), t.minute)
    }
    static func vehicle(_ v: GVehicle) -> [String: Any]? {
        guard v.isMentioned else { return nil }
        var d: [String: Any] = [:]
        if v.type != .unspecified { d["type"] = v.type.rawValue }
        if v.heightFt > 0 { d["height_ft"] = v.heightFt }
        if v.lengthFt > 0 { d["length_ft"] = v.lengthFt }
        if v.weightLb > 0 { d["weight_lb"] = v.weightLb }
        return d.isEmpty ? nil : d
    }

    static func request(_ r: GFlatRequest) -> [String: Any] {
        var d: [String: Any] = [
            "destination": destination(r.destination), "stops": r.stops.stops.map(stop),
            "order": (r.order.inSpokenOrder && r.stops.stops.count > 1) ? "given" : "best",
            "day": r.day.saysTomorrow ? "tomorrow" : "today",
        ]
        if r.start.mentionsStartingPoint, !r.start.name.isEmpty { d["origin"] = ["query": r.start.name, "kind": "place"] }
        if r.arrive.isMentioned {
            if r.arrive.kind == .clockTime { d["arrive_by"] = hhmm(r.arrive) } else { d["arrive_in_min"] = r.arrive.minutes }
        }
        if r.depart.isMentioned {
            if r.depart.kind == .clockTime { d["depart_at"] = hhmm(r.depart) } else { d["depart_in_min"] = r.depart.minutes }
        }
        var avoid: [String] = []
        if r.avoid.avoidsTolls { avoid.append("tolls") }
        if r.avoid.avoidsHighways { avoid.append("highways") }
        if r.avoid.avoidsFerries { avoid.append("ferries") }
        d["avoid"] = avoid
        if r.range.isMentioned { d["fuel_range_mi"] = r.range.miles }
        put(&d, "vehicle", vehicle(r.vehicle))
        return d
    }

    /// `context` is the previous request (as JSON); removing a time clears whichever of the pair is set.
    static func edit(_ e: GFlatEdit, context: [String: Any]) -> [String: Any] {
        var d: [String: Any] = ["remove_stops": e.removed.removedStopNumbers, "add_stops": e.added.stops.map(stop)]
        var clear: [String] = []
        if e.destination.changesDestination { d["destination"] = destination(e.destination.destination) }
        func time(_ t: GTimeEdit, clockKey: String, minKey: String) {
            if t.setsNewTime && t.time.isMentioned {
                if t.time.kind == .clockTime { d[clockKey] = hhmm(t.time) } else { d[minKey] = t.time.minutes }
            } else if t.removesTime {
                clear.append(context[minKey] != nil && context[clockKey] == nil ? minKey : clockKey)
            }
        }
        time(e.arrive, clockKey: "arrive_by", minKey: "arrive_in_min")
        time(e.depart, clockKey: "depart_at", minKey: "depart_in_min")
        var add: [String] = [], rem: [String] = []
        if e.avoid.addsTolls { add.append("tolls") }; if e.avoid.addsHighways { add.append("highways") }
        if e.avoid.addsFerries { add.append("ferries") }
        if e.avoid.removesTolls { rem.append("tolls") }; if e.avoid.removesHighways { rem.append("highways") }
        if e.avoid.removesFerries { rem.append("ferries") }
        d["add_avoid"] = add; d["remove_avoid"] = rem
        if e.range.setsNewRange { d["fuel_range_mi"] = e.range.miles }
        d["clear"] = clear
        return d
    }
}
