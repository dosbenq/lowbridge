import Foundation
import LowbridgeEngine

/// What the driver is driving (LB-030). Stored in metres and kilograms; the screen shows ft/in and lb unless
/// `metric` is on. Persisted in UserDefaults and sent with every route request.
struct VehicleProfile: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case car, van, truck10, truck15, truck26, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .car: "Car"
            case .van: "Cargo van"
            case .truck10: "Rental truck 10 ft"
            case .truck15: "Rental truck 15 ft"
            case .truck26: "Rental truck 26 ft"
            case .custom: "Custom"
            }
        }
    }

    var kind = Kind.car
    var height_m: Double?, width_m: Double?, length_m: Double?, weight_kg: Double?
    var axles: Int?
    var hgv = false
    var metric = false

    private static let ft = 0.3048, lb = 0.45359237
    /// U-Haul spec pages (uhaul.com/Trucks/<size>-Moving-Truck, Cargo-Van), checked 2026-12-14: "Clearance Height"
    /// (outside height) and maximum gross vehicle weight. Width and length are not published there, so left empty.
    static func preset(_ k: Kind) -> VehicleProfile {
        var p = VehicleProfile(kind: k)
        switch k {
        case .car, .custom: break
        case .van: p.height_m = 8 * ft; p.weight_kg = 9070 * lb
        case .truck10: p.height_m = 9 * ft; p.weight_kg = 8600 * lb
        case .truck15: p.height_m = 11 * ft; p.weight_kg = 14500 * lb; p.hgv = true
        case .truck26: p.height_m = 12 * ft; p.weight_kg = 25999 * lb; p.hgv = true
        }
        return p
    }

    /// A heavy truck must have height and weight before routing (matches engine issue #44).
    var missing: [String] { hgv && kind != .car ? (height_m == nil ? ["height"] : []) + (weight_kg == nil ? ["weight"] : []) : [] }

    /// The request's `vehicle`; nil for a car, which the engine treats as unrestricted.
    var request: Vehicle? {
        guard kind != .car else { return nil }
        return Vehicle(height_m: height_m, width_m: width_m, length_m: length_m, weight_kg: weight_kg, hgv: hgv)  // axles: engine has no axle count yet
    }

    var summary: String {
        guard kind != .car else { return "Car" }
        let parts = [height_m.map { Self.length($0, metric) }, weight_kg.map { Self.weight($0, metric) }]
        return ([kind.title] + parts.compactMap { $0 }).joined(separator: " · ")
    }

    static func length(_ m: Double, _ metric: Bool) -> String {
        let inches = Int((m / 0.0254).rounded())
        return metric ? String(format: "%.2f m", m) : "\(inches / 12) ft \(inches % 12) in"
    }
    static func weight(_ kg: Double, _ metric: Bool) -> String {
        metric ? "\(Int(kg.rounded())) kg" : "\(Int((kg / lb).rounded()).formatted()) lb"
    }

    static func load() -> VehicleProfile {
        UserDefaults.standard.string(forKey: "vehicle").flatMap { try? JSONDecoder().decode(Self.self, from: Data($0.utf8)) } ?? VehicleProfile()
    }
    func save() {
        UserDefaults.standard.set(String(decoding: try! JSONEncoder().encode(self), as: UTF8.self), forKey: "vehicle")
    }
}

/// Roads to avoid (LB-052): saved, sent as request options with every route, a change re-routes. The engine
/// treats them as strong preferences and warns when a route still uses one.
struct AvoidOptions: Codable, Equatable {
    var tolls = false, highways = false, ferries = false
    var lefts: Bool?  // "Avoid hard lefts"; optional so a choice saved before there was one still loads
    var hardLefts: Bool {
        get { lefts == true }
        set { lefts = newValue ? true : nil }
    }
    var any: Bool { tolls || highways || ferries || hardLefts }
    var request: RouteOptions? {
        guard any else { return nil }
        var o = RouteOptions(avoid_tolls: tolls, avoid_highways: highways, avoid_ferries: ferries)
        o.no_hard_lefts = lefts  // goes with every request, so a reroute keeps to it too
        return o
    }
    static func load() -> AvoidOptions {
        UserDefaults.standard.string(forKey: "avoid").flatMap { try? JSONDecoder().decode(Self.self, from: Data($0.utf8)) } ?? AvoidOptions()
    }
    func save() { UserDefaults.standard.set(String(decoding: try! JSONEncoder().encode(self), as: UTF8.self), forKey: "avoid") }
}
