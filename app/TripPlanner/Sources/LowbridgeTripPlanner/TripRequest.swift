// TripRequest and TripEdit (docs/interfaces/trip_request.md v1.0), as plain Codable structs.
//
// Reading: an omitted field, `null` and the default are the same (trip_request.md "Conventions"). Writing: every field is
// written, `null` included, in the canonical form of `scripts/voice/score.py` (`canon_request`), so the two agree byte for
// byte on the canonical JSON. `apply(_:)` is a line-for-line port of `apply_edit` there.
import Foundation

public enum PlaceKind: String, Codable, CaseIterable { case place, category, brand }
public enum StopWhere: String, Codable { case on_the_way, near_destination }
public enum StopOrder: String, Codable { case best, given }
public enum Avoid: String, Codable, CaseIterable, Comparable {
    case tolls, highways, ferries
    public static func < (a: Avoid, b: Avoid) -> Bool { a.rawValue < b.rawValue }
}
public enum TripDay: String, Codable { case today, tomorrow }
public enum VehicleType: String, Codable { case car, van, truck, rv }
public enum Clearable: String, Codable, CaseIterable, Comparable {
    case arrive_by, arrive_in_min, depart_at, depart_in_min, fuel_range_mi, vehicle, origin
    public static func < (a: Clearable, b: Clearable) -> Bool { a.rawValue < b.rawValue }
}

public struct TripPlace: Codable, Equatable {
    public var query: String
    public var kind: PlaceKind
    public init(query: String, kind: PlaceKind = .place) { self.query = query; self.kind = kind }
    enum K: String, CodingKey { case query, kind }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        query = try c.decode(String.self, forKey: .query)
        kind = try c.decodeIfPresent(PlaceKind.self, forKey: .kind) ?? .place
    }
}

public struct TripStop: Codable, Equatable {
    public var kind: PlaceKind
    public var query: String
    public var `where`: StopWhere
    /// "destination" when the driver said the stop comes before the destination; the solver puts every stop before the
    /// destination anyway, so this is informational.
    public var before: String?
    public var within_mi: Double?
    public init(kind: PlaceKind, query: String, where w: StopWhere = .on_the_way, before: String? = nil, within_mi: Double? = nil) {
        self.kind = kind; self.query = query; self.where = w; self.before = before; self.within_mi = within_mi
    }
    enum K: String, CodingKey { case kind, query, `where`, before, within_mi }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        kind = try c.decode(PlaceKind.self, forKey: .kind)
        query = try c.decode(String.self, forKey: .query)
        self.where = try c.decodeIfPresent(StopWhere.self, forKey: .where) ?? .on_the_way
        before = try c.decodeIfPresent(String.self, forKey: .before)
        within_mi = try c.decodeIfPresent(Double.self, forKey: .within_mi)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(kind, forKey: .kind); try c.encode(query, forKey: .query); try c.encode(self.where, forKey: .where)
        try c.encode(before, forKey: .before); try c.encode(within_mi, forKey: .within_mi)
    }
}

public struct TripVehicle: Codable, Equatable {
    public var type: VehicleType?
    public var height_ft, length_ft, weight_lb: Double?
    public init(type: VehicleType? = nil, height_ft: Double? = nil, length_ft: Double? = nil, weight_lb: Double? = nil) {
        self.type = type; self.height_ft = height_ft; self.length_ft = length_ft; self.weight_lb = weight_lb
    }
    var isEmpty: Bool { type == nil && height_ft == nil && length_ft == nil && weight_lb == nil }
    enum K: String, CodingKey { case type, height_ft, length_ft, weight_lb }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(type, forKey: .type); try c.encode(height_ft, forKey: .height_ft)
        try c.encode(length_ft, forKey: .length_ft); try c.encode(weight_lb, forKey: .weight_lb)
    }
}

public struct TripRequest: Codable, Equatable {
    public var destination: TripPlace?
    public var origin: TripPlace?
    public var stops: [TripStop]
    public var arrive_by: String?
    public var arrive_in_min: Int?
    public var depart_at: String?
    public var depart_in_min: Int?
    public var day: TripDay
    public var fuel_range_mi: Double?
    public var order: StopOrder
    public var avoid: [Avoid]
    public var vehicle: TripVehicle?

    public init(destination: TripPlace? = nil, origin: TripPlace? = nil, stops: [TripStop] = [], arrive_by: String? = nil,
                arrive_in_min: Int? = nil, depart_at: String? = nil, depart_in_min: Int? = nil, day: TripDay = .today,
                fuel_range_mi: Double? = nil, order: StopOrder = .best, avoid: [Avoid] = [], vehicle: TripVehicle? = nil) {
        self.destination = destination; self.origin = origin; self.stops = stops; self.arrive_by = arrive_by
        self.arrive_in_min = arrive_in_min; self.depart_at = depart_at; self.depart_in_min = depart_in_min; self.day = day
        self.fuel_range_mi = fuel_range_mi; self.order = order; self.avoid = avoid; self.vehicle = vehicle
    }

    enum K: String, CodingKey {
        case destination, origin, stops, arrive_by, arrive_in_min, depart_at, depart_in_min, day, fuel_range_mi, order, avoid, vehicle
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        destination = try c.decodeIfPresent(TripPlace.self, forKey: .destination)
        origin = try c.decodeIfPresent(TripPlace.self, forKey: .origin)
        stops = try c.decodeIfPresent([TripStop].self, forKey: .stops) ?? []
        arrive_by = try c.decodeIfPresent(String.self, forKey: .arrive_by)
        arrive_in_min = try c.decodeIfPresent(Int.self, forKey: .arrive_in_min)
        depart_at = try c.decodeIfPresent(String.self, forKey: .depart_at)
        depart_in_min = try c.decodeIfPresent(Int.self, forKey: .depart_in_min)
        day = try c.decodeIfPresent(TripDay.self, forKey: .day) ?? .today
        fuel_range_mi = try c.decodeIfPresent(Double.self, forKey: .fuel_range_mi)
        order = try c.decodeIfPresent(StopOrder.self, forKey: .order) ?? .best
        avoid = try c.decodeIfPresent([Avoid].self, forKey: .avoid) ?? []
        vehicle = try c.decodeIfPresent(TripVehicle.self, forKey: .vehicle)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(destination, forKey: .destination); try c.encode(origin, forKey: .origin); try c.encode(stops, forKey: .stops)
        try c.encode(arrive_by, forKey: .arrive_by); try c.encode(arrive_in_min, forKey: .arrive_in_min)
        try c.encode(depart_at, forKey: .depart_at); try c.encode(depart_in_min, forKey: .depart_in_min)
        try c.encode(day, forKey: .day); try c.encode(fuel_range_mi, forKey: .fuel_range_mi); try c.encode(order, forKey: .order)
        try c.encode(avoid, forKey: .avoid); try c.encode(vehicle, forKey: .vehicle)
    }

    /// The canonical form of score.py's `canon_request`: `order` is "best" with fewer than two stops, `avoid` sorted, an
    /// all-null vehicle is null. Two requests mean the same trip exactly when their canonical forms are equal.
    public var canonical: TripRequest {
        var r = self
        if r.stops.count < 2 { r.order = .best }
        r.avoid = Array(Set(r.avoid)).sorted()
        if r.vehicle?.isEmpty == true { r.vehicle = nil }
        return r
    }

    /// Problems that make the request unusable (trip_request.md "Validation"); empty when valid.
    public func validate() -> [String] {
        var errs: [String] = []
        for (k, t) in [("arrive_by", arrive_by), ("depart_at", depart_at)] { if let t, TripTime.minutes(t) == nil { errs.append("\(k): not HH:MM") } }
        if arrive_by != nil && arrive_in_min != nil { errs.append("arrive_by and arrive_in_min both set") }
        if depart_at != nil && depart_in_min != nil { errs.append("depart_at and depart_in_min both set") }
        for (k, v) in [("arrive_in_min", arrive_in_min), ("depart_in_min", depart_in_min)] { if let v, !(1...1440).contains(v) { errs.append("\(k): not 1...1440") } }
        if let r = fuel_range_mi, !(1...1000).contains(r) { errs.append("fuel_range_mi: not 1...1000") }
        if stops.count > 4 { errs.append("stops: more than 4") }
        if Set(avoid).count != avoid.count { errs.append("avoid: duplicates") }
        for p in [destination, origin].compactMap({ $0 }) where p.query.trimmingCharacters(in: .whitespaces).isEmpty { errs.append("empty query") }
        for (i, s) in stops.enumerated() {
            if s.query.trimmingCharacters(in: .whitespaces).isEmpty { errs.append("stops[\(i)]: empty query") }
            if let w = s.within_mi, !(0.1...100).contains(w) { errs.append("stops[\(i)].within_mi: not 0.1...100") }
        }
        return errs
    }
}

/// A follow-up (trip_request.md "TripEdit"): applied to the previous request with `TripRequest.apply(_:)`.
public struct TripEdit: Codable, Equatable {
    public var destination: TripPlace?
    public var origin: TripPlace?
    public var remove_stops: [Int]
    public var add_stops: [TripStop]
    public var arrive_by: String?
    public var arrive_in_min: Int?
    public var depart_at: String?
    public var depart_in_min: Int?
    public var day: TripDay?
    public var fuel_range_mi: Double?
    public var order: StopOrder?
    public var vehicle: TripVehicle?
    public var add_avoid: [Avoid]
    public var remove_avoid: [Avoid]
    public var clear: [Clearable]

    public init(destination: TripPlace? = nil, origin: TripPlace? = nil, remove_stops: [Int] = [], add_stops: [TripStop] = [],
                arrive_by: String? = nil, arrive_in_min: Int? = nil, depart_at: String? = nil, depart_in_min: Int? = nil,
                day: TripDay? = nil, fuel_range_mi: Double? = nil, order: StopOrder? = nil, vehicle: TripVehicle? = nil,
                add_avoid: [Avoid] = [], remove_avoid: [Avoid] = [], clear: [Clearable] = []) {
        self.destination = destination; self.origin = origin; self.remove_stops = remove_stops; self.add_stops = add_stops
        self.arrive_by = arrive_by; self.arrive_in_min = arrive_in_min; self.depart_at = depart_at; self.depart_in_min = depart_in_min
        self.day = day; self.fuel_range_mi = fuel_range_mi; self.order = order; self.vehicle = vehicle
        self.add_avoid = add_avoid; self.remove_avoid = remove_avoid; self.clear = clear
    }
    enum K: String, CodingKey {
        case destination, origin, remove_stops, add_stops, arrive_by, arrive_in_min, depart_at, depart_in_min, day, fuel_range_mi, order,
             vehicle, add_avoid, remove_avoid, clear
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        destination = try c.decodeIfPresent(TripPlace.self, forKey: .destination)
        origin = try c.decodeIfPresent(TripPlace.self, forKey: .origin)
        remove_stops = try c.decodeIfPresent([Int].self, forKey: .remove_stops) ?? []
        add_stops = try c.decodeIfPresent([TripStop].self, forKey: .add_stops) ?? []
        arrive_by = try c.decodeIfPresent(String.self, forKey: .arrive_by)
        arrive_in_min = try c.decodeIfPresent(Int.self, forKey: .arrive_in_min)
        depart_at = try c.decodeIfPresent(String.self, forKey: .depart_at)
        depart_in_min = try c.decodeIfPresent(Int.self, forKey: .depart_in_min)
        day = try c.decodeIfPresent(TripDay.self, forKey: .day)
        fuel_range_mi = try c.decodeIfPresent(Double.self, forKey: .fuel_range_mi)
        order = try c.decodeIfPresent(StopOrder.self, forKey: .order)
        vehicle = try c.decodeIfPresent(TripVehicle.self, forKey: .vehicle)
        add_avoid = try c.decodeIfPresent([Avoid].self, forKey: .add_avoid) ?? []
        remove_avoid = try c.decodeIfPresent([Avoid].self, forKey: .remove_avoid) ?? []
        clear = try c.decodeIfPresent([Clearable].self, forKey: .clear) ?? []
    }

    /// Problems with this edit against `previous` (trip_request.md: an index outside the previous stops, or a cleared field
    /// that is also set, is invalid and the app asks the driver again).
    public func validate(against previous: TripRequest) -> [String] {
        var errs: [String] = []
        if Set(remove_stops).count != remove_stops.count || remove_stops.contains(where: { $0 < 0 }) { errs.append("remove_stops: not distinct non-negative") }
        if remove_stops.contains(where: { $0 >= previous.stops.count }) { errs.append("remove_stops: index outside the previous stops") }
        let set: [Clearable: Bool] = [.arrive_by: arrive_by != nil, .arrive_in_min: arrive_in_min != nil, .depart_at: depart_at != nil,
                                      .depart_in_min: depart_in_min != nil, .fuel_range_mi: fuel_range_mi != nil,
                                      .vehicle: vehicle != nil, .origin: origin != nil]
        for k in clear where set[k] == true { errs.append("clear: \(k.rawValue) is also set") }
        return errs
    }
}

public enum TripEditError: Error, Equatable, CustomStringConvertible {
    case invalid([String])
    public var description: String { if case .invalid(let e) = self { return "invalid edit: " + e.joined(separator: "; ") }; return "" }
}

extension TripRequest {
    /// The request `edit` makes of this one (trip_request.md "TripEdit"; the same as `apply_edit` in scripts/voice/score.py):
    /// `clear`, then `remove_stops`, then every other field; added stops go last. Throws for an invalid edit.
    public func apply(_ e: TripEdit) throws -> TripRequest {
        let errs = e.validate(against: self)
        guard errs.isEmpty else { throw TripEditError.invalid(errs) }
        var r = canonical
        for k in e.clear {
            switch k {
            case .arrive_by: r.arrive_by = nil
            case .arrive_in_min: r.arrive_in_min = nil
            case .depart_at: r.depart_at = nil
            case .depart_in_min: r.depart_in_min = nil
            case .fuel_range_mi: r.fuel_range_mi = nil
            case .vehicle: r.vehicle = nil
            case .origin: r.origin = nil
            }
        }
        let drop = Set(e.remove_stops)
        r.stops = r.stops.enumerated().filter { !drop.contains($0.offset) }.map(\.element) + e.add_stops
        if let v = e.destination { r.destination = v }
        if let v = e.origin { r.origin = v }
        if let v = e.arrive_by { r.arrive_by = v; r.arrive_in_min = nil }
        if let v = e.arrive_in_min { r.arrive_in_min = v; r.arrive_by = nil }
        if let v = e.depart_at { r.depart_at = v; r.depart_in_min = nil }
        if let v = e.depart_in_min { r.depart_in_min = v; r.depart_at = nil }
        if let v = e.day { r.day = v }
        if let v = e.fuel_range_mi { r.fuel_range_mi = v }
        if let v = e.order { r.order = v }
        if let v = e.vehicle { r.vehicle = v }
        r.avoid = Array(Set(r.avoid).union(e.add_avoid).subtracting(e.remove_avoid)).sorted()
        return r.canonical
    }
}

/// "HH:MM" local clock times.
public enum TripTime {
    public static func minutes(_ s: String) -> Int? {
        let p = s.split(separator: ":")
        guard s.count == 5, p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }
    public static func string(minutes m: Int) -> String {
        let x = ((m % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", x / 60, x % 60)
    }
}
