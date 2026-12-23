import Foundation

// NAV-12: a rough toll cost RANGE for a route, from the toll stretches the engine reports (route.md `tolls`) and a bundled table of
// published car rates per state (Resources/toll_rates.json, sources and licences in results/nav/NAV-12.md). Never an exact price:
// the low end is the cheapest way to pay (transponder, off-peak), the high end the dearest (pay by plate or mail, peak).

/// One toll stretch of a route, as the engine reports it.
public struct TollStretch: Equatable {
    public var name: String
    /// "road", "bridge" or "tunnel".
    public var kind: String
    public var lengthMetres: Double
    public var lat: Double, lon: Double
    public init(name: String, kind: String, lengthMetres: Double, lat: Double, lon: Double) {
        self.name = name; self.kind = kind; self.lengthMetres = lengthMetres; self.lat = lat; self.lon = lon
    }
}

public struct TollStretchEstimate: Equatable {
    public var stretch: TollStretch
    public var state: String?
    /// nil when the table has no figure for this state and kind.
    public var low: Double?, high: Double?
    public var note: String
}

public struct TollEstimate: Equatable {
    /// Sum over the stretches that have a figure.
    public var low: Double, high: Double
    public var stretches: [TollStretchEstimate]
    /// Stretches without a figure: the route has a toll there but the range above does not include it.
    public var unpriced: [TollStretchEstimate] { stretches.filter { $0.low == nil } }
    public var isComplete: Bool { unpriced.isEmpty }
    /// Distinct toll roads (by name) with no figure.
    public var unpricedRoadCount: Int { Set(unpriced.map(\.stretch.name)).count }
}

public enum TollEstimator {
    struct Rate: Decodable { var perMileLow: Double?, perMileHigh: Double?, crossingLow: Double?, crossingHigh: Double?, note: String? }
    struct Facility: Decodable { var match: [String]; var low: Double?, high: Double?; var note: String? }
    struct File: Decodable { var schema: String; var facilities: [Facility]; var states: [String: Rate] }
    static let table: File = {
        guard let u = Bundle.module.url(forResource: "toll_rates", withExtension: "json"), let d = try? Data(contentsOf: u),
              let f = try? JSONDecoder().decode(File.self, from: d), f.schema == "lowbridge.tollrates.v1" else { return File(schema: "", facilities: [], states: [:]) }
        return f
    }()
    static var rates: [String: Rate] { table.states }

    /// The state's USPS code for a point (inside an outline, else the nearest outline), nil outside the US.
    public static func state(lat: Double, lon: Double) -> String? { StateOutlines.shared.state(lat: lat, lon: lon) }

    public static func estimate(_ stretches: [TollStretch]) -> TollEstimate {
        var out: [TollStretchEstimate] = [], lo = 0.0, hi = 0.0
        for s in stretches {
            let st = state(lat: s.lat, lon: s.lon), r = st.flatMap { rates[$0] }
            let miles = s.lengthMetres / FuelEconomy.metresPerMile
            var e = TollStretchEstimate(stretch: s, state: st, low: nil, high: nil, note: "no published rate in the table")
            if let f = table.facilities.first(where: { f in f.match.contains { s.name.localizedCaseInsensitiveContains($0) } }) {
                e.low = f.low; e.high = f.high; e.note = f.low == nil ? "unpriced: " + (f.note ?? "no figure") : "flat rate, " + (f.note ?? "named facility")
            } else if let r {
                if s.kind != "road", let a = r.crossingLow, let b = r.crossingHigh {
                    e.low = a; e.high = b; e.note = "flat crossing rate"
                } else if let a = r.perMileLow, let b = r.perMileHigh {
                    e.low = a * miles; e.high = b * miles; e.note = "per-mile rate x length"
                }
            }
            lo += e.low ?? 0; hi += e.high ?? 0
            out.append(e)
        }
        return TollEstimate(low: lo, high: hi, stretches: out)
    }
}

/// Fuel plus tolls for one route, as the route card shows it.
public struct RouteCostLine: Equatable {
    public var fuelUSD: Double
    public var tolls: TollEstimate?
    public var fuelIsAssumed: Bool
    public var totalLow: Double { fuelUSD + (tolls?.low ?? 0) }
    public var totalHigh: Double { fuelUSD + (tolls?.high ?? 0) }

    public static func make(distanceMetres: Double, tolls: [TollStretch]?, vehicle: VehicleFuel = .assumedDefault) -> RouteCostLine {
        let fuel = TripCost.estimate(.init(days: [TripDay(distanceMetres: distanceMetres)], vehicle: vehicle)).fuelTotal
        return RouteCostLine(fuelUSD: fuel, tolls: tolls.map(TollEstimator.estimate), fuelIsAssumed: vehicle.economyIsAssumed || vehicle.priceIsAssumed)
    }

    static func usd(_ v: Double) -> String { v < 10 ? String(format: "$%.2f", v) : String(format: "$%.0f", v) }
    static func roads(_ n: Int) -> String { n == 1 ? "1 road" : "\(n) roads" }
    static func range(_ a: Double, _ b: Double) -> String {
        abs(a - b) < 0.005 ? usd(a) : "\(usd(a))–\(usd(b))"
    }

    /// "Fuel about $14 · tolls $4–9"; no tolls: "Fuel about $14 · no tolls"; tolls without a rate: "… · tolls (no estimate)".
    public var text: String {
        var parts = ["Fuel about \(Self.usd(fuelUSD))"]
        if let t = tolls {
            if t.stretches.isEmpty { parts.append("no tolls") }
            else if t.low == 0 && t.high == 0 && !t.isComplete { parts.append("tolls not included: \(Self.roads(t.unpricedRoadCount)) with no rate") }
            else { parts.append("tolls \(Self.range(t.low, t.high))" + (t.isComplete ? "" : ", plus tolls on \(Self.roads(t.unpricedRoadCount)) with no rate")) }
        }
        return parts.joined(separator: " · ")
    }
}

/// Point-in-polygon over the bundled state outlines (Census cartographic boundaries, 1:20m).
final class StateOutlines: @unchecked Sendable {
    static let shared = StateOutlines()
    struct Ring { var pts: [(Double, Double)]; var minX, maxX, minY, maxY: Double }
    private struct File: Decodable { var states: [String: [[[Double]]]] }
    private var rings: [(String, Ring)] = []
    init() {
        guard let u = Bundle.module.url(forResource: "us_states", withExtension: "json"), let d = try? Data(contentsOf: u),
              let f = try? JSONDecoder().decode(File.self, from: d) else { return }
        for (st, rs) in f.states { for r in rs {
            let p = r.map { ($0[0], $0[1]) }
            rings.append((st, Ring(pts: p, minX: p.map(\.0).min()!, maxX: p.map(\.0).max()!, minY: p.map(\.1).min()!, maxY: p.map(\.1).max()!)))
        } }
    }
    func state(lat: Double, lon: Double) -> String? {
        for (st, r) in rings where lon >= r.minX && lon <= r.maxX && lat >= r.minY && lat <= r.maxY && Self.inside(r.pts, lon, lat) { return st }
        // The 1:20m outlines are coarse near coasts and rivers: take the nearest outline within about 15 km.
        var best: (Double, String)?
        let c = cos(lat * .pi / 180)
        for (st, r) in rings {
            var prev = r.pts[r.pts.count - 1]
            for q in r.pts {
                let d = Self.segDist(lon, lat, prev, q, c)
                if best == nil || d < best!.0 { best = (d, st) }
                prev = q
            }
        }
        if let b = best, b.0 < 0.14 { return b.1 }
        return nil
    }
    static func inside(_ p: [(Double, Double)], _ x: Double, _ y: Double) -> Bool {
        var ins = false, j = p.count - 1
        for i in 0..<p.count {
            if (p[i].1 > y) != (p[j].1 > y), x < (p[j].0 - p[i].0) * (y - p[i].1) / (p[j].1 - p[i].1) + p[i].0 { ins.toggle() }
            j = i
        }
        return ins
    }
    static func segDist(_ x: Double, _ y: Double, _ a: (Double, Double), _ b: (Double, Double), _ c: Double) -> Double {
        let ax = a.0 * c, bx = b.0 * c, px = x * c
        let dx = bx - ax, dy = b.1 - a.1, l2 = dx * dx + dy * dy
        let t = l2 == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (y - a.1) * dy) / l2))
        let ex = ax + t * dx - px, ey = a.1 + t * dy - y
        return (ex * ex + ey * ey).squareRoot()
    }
}
