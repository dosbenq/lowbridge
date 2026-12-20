import Foundation
import LowbridgeStayPrices
import LowbridgeTripCost
import LowbridgeTripDays
import LowbridgeTripModel

// The trip screen's view model (PL-8). Names that exist in more than one package (Traveller, FuelEconomy, TripDay, StayPlace) are module-qualified.

public struct TripScreenOptions: Equatable {
    /// The drive-time limit per day (PL-5 `DaySplitOptions`): a day longer than its limit is flagged `overLimit`.
    public var limits: DaySplitOptions
    public var stayType: StayType
    /// Fuel price per US gallon; nil uses the assumed default and says so.
    public var fuelPricePerGallonUS: Double?
    public init(limits: DaySplitOptions = DaySplitOptions(), stayType: StayType = .midrangeHotel, fuelPricePerGallonUS: Double? = nil) {
        self.limits = limits; self.stayType = stayType; self.fuelPricePerGallonUS = fuelPricePerGallonUS
    }
}

public struct StopRow: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let kind: StopKind
    /// Nights stayed here after this day (0 when none).
    public let nights: Int
    public let lat: Double
    public let lon: Double
}

public struct DaySection: Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    /// 1-based, shown in the legend and list so colour is never the only cue.
    public var number: Int { index + 1 }
    public let title: String
    public let date: String?
    public let colour: DayColour
    /// `[lat, lon]` pairs in driving order, all legs joined.
    public let polyline: [[Double]]
    public let stops: [StopRow]
    public let driveSeconds: Double
    public let distanceM: Double
    public let limitHours: Double
    public let overLimit: Bool
    public var driveText: String { TripFormat.duration(seconds: driveSeconds) }
    public var distanceText: String { TripFormat.miles(metres: distanceM) }
    public var limitText: String { TripFormat.duration(seconds: limitHours * 3600) }
}

public struct CostSegment: Equatable, Identifiable {
    public var id: String { label }
    public let label: String
    /// Typical amount in USD.
    public let usd: Double
    /// Share of the typical total, 0...1.
    public let fraction: Double
    public let text: String
}

public struct PersonShare: Equatable, Identifiable {
    public var id: String { name + String(index) }
    let index: Int
    public let name: String
    public let typicalText: String
    public let rangeText: String
}

public struct CostBar: Equatable {
    public let segments: [CostSegment]
    public let totalText: String
    public let rangeText: String
    public let perPerson: [PersonShare]
    /// Always shown with the bar: these are estimates, not quotes.
    public let note: String
    public let assumptions: [String]
}

public struct TripScreenModel: Equatable {
    public let name: String
    public let days: [DaySection]
    public let cost: CostBar
    /// south, west, north, east of every route point; nil when the trip has none.
    public let bounds: (south: Double, west: Double, north: Double, east: Double)?
    public var totalDriveText: String { TripFormat.duration(seconds: days.reduce(0) { $0 + $1.driveSeconds }) }
    public var totalDistanceText: String { TripFormat.miles(metres: days.reduce(0) { $0 + $1.distanceM }) }
    public var overLimitDays: [DaySection] { days.filter(\.overLimit) }

    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.days == b.days && a.cost == b.cost && a.bounds?.south == b.bounds?.south && a.bounds?.west == b.bounds?.west
            && a.bounds?.north == b.bounds?.north && a.bounds?.east == b.bounds?.east
    }

    /// Stored days are authoritative: a saved trip is shown as saved, never re-split. The limit only decides the `overLimit` flag.
    public init(trip: Trip, options: TripScreenOptions = TripScreenOptions()) {
        name = trip.name
        let lastIndex = trip.days.count - 1
        var sections: [DaySection] = []
        for (i, day) in trip.days.enumerated() {
            var line: [[Double]] = []
            var stops: [StopRow] = []
            func add(_ s: Stop, nights: Int) {
                if let last = stops.last, last.id == s.id { return }  // an overnight stop is the end of one leg and the start of the next
                stops.append(StopRow(id: s.id, name: s.name, kind: s.kind, nights: nights, lat: s.lat, lon: s.lon))
            }
            for leg in day.legs {
                add(leg.from, nights: 0)
                for p in leg.polyline { line.append([p.lat, p.lon]) }
                add(leg.to, nights: 0)
            }
            let endNights = Self.nightsAfter(day: i, last: lastIndex, stop: day.legs.last?.to)
            if let e = stops.last { stops[stops.count - 1] = StopRow(id: e.id, name: e.name, kind: e.kind, nights: endNights, lat: e.lat, lon: e.lon) }
            let secs = day.legs.reduce(0) { $0 + $1.durationS }
            let limit = options.limits.maxDriveHoursPerDay[i] ?? options.limits.maxDriveHours
            sections.append(DaySection(index: i, title: "Day \(i + 1)", date: day.date, colour: DayPalette.colour(forDay: i), polyline: line,
                                       stops: stops, driveSeconds: secs, distanceM: day.legs.reduce(0) { $0 + $1.distanceM },
                                       limitHours: limit, overLimit: limit > 0 && secs > limit * 3600 + 1e-6))
        }
        days = sections
        let pts = sections.flatMap(\.polyline)
        bounds = pts.isEmpty ? nil : (pts.map { $0[0] }.min()!, pts.map { $0[1] }.min()!, pts.map { $0[0] }.max()!, pts.map { $0[1] }.max()!)
        cost = Self.costBar(trip: trip, sections: sections, options: options)
    }

    /// Nights spent at the end of a day. Not the last day: `stay_nights` if set, else 1. The last day: `stay_nights` if set, else 0 (the trip is over).
    static func nightsAfter(day: Int, last: Int, stop: Stop?) -> Int {
        if let n = stop?.stayNights { return max(0, n) }
        return day < last ? 1 : 0
    }

    static func season(startDate: String?) -> StaySeason {
        guard let s = startDate, s.count >= 7, let m = Int(s.dropFirst(5).prefix(2)) else { return .offSeason }
        return (6...8).contains(m) ? .peak : .offSeason
    }

    static func costBar(trip: Trip, sections: [DaySection], options: TripScreenOptions) -> CostBar {
        let season = season(startDate: trip.startDate)
        var nights: [TripNight] = []
        for (i, day) in trip.days.enumerated() {
            guard let end = day.legs.last?.to else { continue }
            let n = nightsAfter(day: i, last: trip.days.count - 1, stop: end)
            for _ in 0..<n {
                nights.append(TripNight(type: options.stayType, season: season, place: .coordinate(lat: end.lat, lon: end.lon)))
            }
        }
        var vehicle = VehicleFuel.assumedDefault
        if let v = trip.group.vehicle {
            vehicle.economy = v.fuelEconomy.litresPer100km > 0 && v.fuelEconomy.value > 0
                ? .litresPer100km(v.fuelEconomy.litresPer100km) : vehicle.economy
            vehicle.economyIsAssumed = false
        }
        if let p = options.fuelPricePerGallonUS { vehicle.price = .perGallonUS(p); vehicle.priceIsAssumed = false }
        let travellers = trip.group.travellers.map { LowbridgeTripCost.Traveller(name: $0.name, weight: $0.shareWeight) }
        let input = TripCostInput(days: sections.map { LowbridgeTripCost.TripDay(distanceMetres: $0.distanceM) }, nights: nights, vehicle: vehicle,
                                  travellers: travellers.isEmpty ? [LowbridgeTripCost.Traveller(name: "You")] : travellers)
        let r = TripCost.estimate(input)
        var assumptions = r.assumptions
        if trip.startDate == nil { assumptions.append("no start date: stays use off-season prices") }
        assumptions.append("stays priced as \(options.stayType.rawValue.replacingOccurrences(of: "-", with: " "))")
        if trip.group.travellers.isEmpty { assumptions.append("no travellers saved: shown for one person") }
        let total = r.total.typical
        func seg(_ label: String, _ v: Double) -> CostSegment {
            CostSegment(label: label, usd: v, fraction: total > 0 ? v / total : 0, text: TripFormat.dollars(v))
        }
        return CostBar(segments: [seg("Fuel", r.fuelTotal), seg("Stays", r.stayTotal.typical)],
                       totalText: TripFormat.dollars(total), rangeText: TripFormat.dollarRange(low: r.total.low, high: r.total.high),
                       perPerson: r.perTraveller.enumerated().map { i, t in
                           PersonShare(index: i, name: t.name, typicalText: TripFormat.dollars(t.typical), rangeText: TripFormat.dollarRange(low: t.low, high: t.high))
                       },
                       note: "Estimate, not a quote. Fuel and stays only.", assumptions: assumptions)
    }
}
