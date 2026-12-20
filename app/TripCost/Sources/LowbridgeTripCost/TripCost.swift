import Foundation
import LowbridgeStayPrices

// MARK: - Inputs

/// Vehicle fuel economy, in either unit. Both convert to litres per 100 km internally.
public enum FuelEconomy: Equatable {
    case litresPer100km(Double)
    case mpgUS(Double)

    public static let litresPerUSGallon = 3.785411784
    public static let metresPerMile = 1609.344

    /// Litres burned per 100 km, or nil if the value is not a positive finite number.
    public var litresPer100km: Double? {
        switch self {
        case .litresPer100km(let v): return v.isFinite && v > 0 ? v : nil
        case .mpgUS(let mpg):
            guard mpg.isFinite, mpg > 0 else { return nil }
            // 100 km in miles / mpg = gallons; times litres per gallon.
            return (100_000 / FuelEconomy.metresPerMile) / mpg * FuelEconomy.litresPerUSGallon
        }
    }
}

/// Fuel price in USD, per litre or per US gallon.
public enum FuelPrice: Equatable {
    case perLitre(Double)
    case perGallonUS(Double)

    public var perLitre: Double? {
        switch self {
        case .perLitre(let v): return v.isFinite && v >= 0 ? v : nil
        case .perGallonUS(let v): return v.isFinite && v >= 0 ? v / FuelEconomy.litresPerUSGallon : nil
        }
    }
}

/// Fuel economy and price. `assumed` marks values that are defaults rather than something the user supplied.
public struct VehicleFuel: Equatable {
    public var economy: FuelEconomy
    public var price: FuelPrice
    public var economyIsAssumed: Bool
    public var priceIsAssumed: Bool

    public init(economy: FuelEconomy, price: FuelPrice, economyIsAssumed: Bool = false, priceIsAssumed: Bool = false) {
        self.economy = economy; self.price = price
        self.economyIsAssumed = economyIsAssumed; self.priceIsAssumed = priceIsAssumed
    }

    /// Assumption, not data: 25 mpg and $3.50 per US gallon. Replace with the user's vehicle and local price.
    public static let assumedDefault = VehicleFuel(economy: .mpgUS(25), price: .perGallonUS(3.50),
                                                   economyIsAssumed: true, priceIsAssumed: true)
}

/// Where a night is spent: a Census division, a coordinate (resolved with StayPrices.region), or unknown.
public enum StayPlace: Equatable {
    case region(StayRegion)
    case coordinate(lat: Double, lon: Double)
    case unknown
}

public struct TripDay: Equatable {
    public var distanceMetres: Double
    public init(distanceMetres: Double) { self.distanceMetres = distanceMetres }
}

public struct TripNight: Equatable {
    public var type: StayType
    public var season: StaySeason
    public var place: StayPlace
    public init(type: StayType, season: StaySeason = .offSeason, place: StayPlace = .unknown) {
        self.type = type; self.season = season; self.place = place
    }
}

public struct Traveller: Equatable {
    public var name: String
    /// Relative share of the cost. Must be finite and >= 0; weights are normalised.
    public var weight: Double
    public init(name: String, weight: Double = 1) { self.name = name; self.weight = weight }
}

public struct TripCostInput: Equatable {
    public var days: [TripDay]
    public var nights: [TripNight]
    public var vehicle: VehicleFuel
    public var travellers: [Traveller]
    public init(days: [TripDay], nights: [TripNight] = [], vehicle: VehicleFuel = .assumedDefault,
                travellers: [Traveller] = [Traveller(name: "Traveller 1")]) {
        self.days = days; self.nights = nights; self.vehicle = vehicle; self.travellers = travellers
    }
}

// MARK: - Outputs

/// A low / typical / high amount in USD, unrounded.
public struct CostBand: Equatable {
    public var low: Double
    public var typical: Double
    public var high: Double
    public static let zero = CostBand(low: 0, typical: 0, high: 0)
    public init(low: Double, typical: Double, high: Double) { self.low = low; self.typical = typical; self.high = high }
    static func + (a: CostBand, b: CostBand) -> CostBand {
        CostBand(low: a.low + b.low, typical: a.typical + b.typical, high: a.high + b.high)
    }
    func scaled(_ f: Double) -> CostBand { CostBand(low: low * f, typical: typical * f, high: high * f) }
}

public struct DayFuelCost: Equatable {
    public var distanceMetres: Double
    public var litres: Double
    public var usd: Double
}

public struct NightStayCost: Equatable {
    public var band: CostBand
    /// The division the band came from, or nil when the national average fallback was used.
    public var region: StayRegion?
}

public struct TravellerShare: Equatable {
    public var name: String
    public var low: Double
    public var typical: Double
    public var high: Double
}

public struct TripCostResult: Equatable {
    public var currency = "USD"
    /// Always true: every figure is an estimate. Fuel is exact arithmetic on assumed or supplied inputs, stays are rough bands.
    public var isEstimate = true
    public var fuelPerDay: [DayFuelCost]
    public var stayPerNight: [NightStayCost]
    public var fuelTotal: Double
    public var stayTotal: CostBand
    /// Fuel plus stays, as a band (fuel is the same in all three).
    public var total: CostBand
    public var perTraveller: [TravellerShare]
    public var assumptions: [String]

    /// Round to cents for display only. Calculations never round.
    public static func displayCents(_ usd: Double) -> Double { (usd * 100).rounded() / 100 }
}

// MARK: - Model

public enum TripCost {
    public static let fallbackNote = "no region known for a night: used the average of all nine regional bands"

    public static func estimate(_ input: TripCostInput) -> TripCostResult {
        var assumptions = [
            "All amounts are USD estimates, not quotes. Stay bands are rough bundled figures, not live prices.",
            "Fuel cost = distance x fuel economy x fuel price. Tolls, parking, food, tickets and vehicle wear are not included.",
        ]

        // Fuel
        let litresPer100 = input.vehicle.economy.litresPer100km
        let pricePerLitre = input.vehicle.price.perLitre
        if litresPer100 == nil { assumptions.append("fuel economy was invalid: fuel cost counted as 0") }
        if pricePerLitre == nil { assumptions.append("fuel price was invalid: fuel cost counted as 0") }
        if input.vehicle.economyIsAssumed { assumptions.append("fuel economy is an assumed default (25 mpg), not the user's vehicle") }
        if input.vehicle.priceIsAssumed { assumptions.append("fuel price is an assumed default ($3.50 per US gallon), not a local price") }

        let fuel: [DayFuelCost] = input.days.map { day in
            let d = day.distanceMetres.isFinite ? max(0, day.distanceMetres) : 0
            let litres = (litresPer100 ?? 0) * d / 100_000
            return DayFuelCost(distanceMetres: d, litres: litres, usd: litres * (pricePerLitre ?? 0))
        }
        let fuelTotal = fuel.reduce(0) { $0 + $1.usd }

        // Stays
        var usedFallback = false
        var missingRecord = false
        let stays: [NightStayCost] = input.nights.map { night in
            var region: StayRegion?
            switch night.place {
            case .region(let r): region = r
            case .coordinate(let lat, let lon): region = StayPrices.region(forLat: lat, lon: lon)
            case .unknown: region = nil
            }
            if let r = region, let b = StayPrices.estimate(region: r, type: night.type, season: night.season) {
                return NightStayCost(band: CostBand(low: Double(b.low), typical: Double(b.typical), high: Double(b.high)), region: r)
            }
            // Fallback: mean of every region that has a record for this type and season.
            let bands = StayRegion.allCases.compactMap { StayPrices.estimate(region: $0, type: night.type, season: night.season) }
            if bands.isEmpty { missingRecord = true; return NightStayCost(band: .zero, region: nil) }
            usedFallback = true
            let n = Double(bands.count)
            return NightStayCost(band: CostBand(low: Double(bands.reduce(0) { $0 + $1.low }) / n,
                                                typical: Double(bands.reduce(0) { $0 + $1.typical }) / n,
                                                high: Double(bands.reduce(0) { $0 + $1.high }) / n), region: nil)
        }
        if usedFallback { assumptions.append(fallbackNote) }
        if missingRecord { assumptions.append("no stay price record for some nights: counted as 0") }
        if input.nights.isEmpty { assumptions.append("no nights stayed: stay cost is 0") }
        let stayTotal = stays.reduce(CostBand.zero) { $0 + $1.band }
        let total = CostBand(low: fuelTotal, typical: fuelTotal, high: fuelTotal) + stayTotal

        // Split
        let weights = input.travellers.map { $0.weight.isFinite && $0.weight > 0 ? $0.weight : 0 }
        let sum = weights.reduce(0, +)
        var fractions: [Double]
        if input.travellers.isEmpty {
            fractions = []
            assumptions.append("no travellers given: no per-traveller split")
        } else if sum > 0 {
            fractions = weights.map { $0 / sum }
            if Set(weights).count > 1 { assumptions.append("split is weighted by the share weights given") }
            else { assumptions.append("split equally between travellers") }
        } else {
            fractions = Array(repeating: 1.0 / Double(input.travellers.count), count: input.travellers.count)
            assumptions.append("share weights were all zero or invalid: split equally")
        }
        let shares = zip(input.travellers, fractions).map { t, f in
            TravellerShare(name: t.name, low: total.low * f, typical: total.typical * f, high: total.high * f)
        }

        return TripCostResult(fuelPerDay: fuel, stayPerNight: stays, fuelTotal: fuelTotal, stayTotal: stayTotal,
                              total: total, perTraveller: shares, assumptions: assumptions)
    }
}
