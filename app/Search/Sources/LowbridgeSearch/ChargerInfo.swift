import Foundation

/// What OpenStreetMap says about one charger: its plugs, their top power and who may use it. Only what the data has: a charger
/// with nothing tagged has no `ChargerInfo`, and nothing here says a charger is free, working or available.
///
/// The search index has a charger's name and place only, so these tags ship in `ev-chargers.tsv`, keyed by OSM id and made by
/// `scripts/ev/build_chargers.py` (OpenStreetMap data, ODbL).
public struct ChargerInfo: Equatable, Sendable {
    public enum Plug: String, CaseIterable, Sendable {
        case nacs = "N", ccs = "C", j1772 = "J", chademo = "H", type2 = "T", outlet = "O"
        public var label: String {
            switch self {
            case .nacs: return "Tesla (NACS)"
            case .ccs: return "CCS"
            case .j1772: return "J1772"
            case .chademo: return "CHAdeMO"
            case .type2: return "Type 2"
            case .outlet: return "Wall outlet"
            }
        }
    }
    public enum Access: Equatable, Sendable { case notSaid, customers, restricted }
    public struct Socket: Equatable, Sendable { public var plug: Plug, kW: Double? }

    public var sockets: [Socket]
    /// Power tagged for the station as a whole, not for a plug.
    public var stationKW: Double?
    public var access: Access

    /// "Tesla (NACS) 250 kW · CCS · J1772 7.2 kW", "Customers only · J1772"; nil when there is nothing to say.
    public var summary: String? {
        var parts: [String] = []
        switch access {
        case .restricted: parts.append("Not for public use")
        case .customers: parts.append("Customers only")
        case .notSaid: break
        }
        parts += sockets.map { s in s.kW.map { "\(s.plug.label) \(Self.power($0))" } ?? s.plug.label }
        if let k = stationKW, !sockets.contains(where: { $0.kW != nil }) { parts.append("up to \(Self.power(k))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The words for a charger in a list: what is known, else that the plug is not listed.
    public static func line(_ info: ChargerInfo?) -> String {
        guard let info, let s = info.summary else { return unlisted }
        return info.sockets.isEmpty ? "\(s) · \(unlisted)" : s
    }
    public static let unlisted = "Plug type not listed"
    /// Shown under a list of chargers.
    public static let caveat = "Plug and speed come from OpenStreetMap and can be out of date. Lowbridge can't tell whether a charger is working or free to use."

    static func power(_ kW: Double) -> String {
        (kW == kW.rounded() ? String(Int(kW)) : String(format: "%.1f", kW)) + " kW"
    }

    /// One data line after its OSM id: plugs, station kW, access, separated by tabs (trailing empty fields left out).
    static func parse(fields: [Substring]) -> ChargerInfo {
        func field(_ i: Int) -> Substring { i < fields.count ? fields[i] : "" }
        let sockets = field(0).split(separator: ",").compactMap { s in
            s.first.flatMap { Plug(rawValue: String($0)) }.map { Socket(plug: $0, kW: Double(s.dropFirst())) }
        }
        return ChargerInfo(sockets: sockets, stationKW: Double(field(1)), access: field(2) == "r" ? .restricted : field(2) == "c" ? .customers : .notSaid)
    }
}

/// The bundled charger table, read once on first use.
public enum ChargerDirectory {
    public static func info(osm: String) -> ChargerInfo? { table[osm] }
    /// True for a charger tagged as not for public use: it is left out of "chargers near me" and along a route.
    public static func isRestricted(osm: String) -> Bool { table[osm]?.access == .restricted }

    static let table: [String: ChargerInfo] = {
        guard let url = Bundle.module.url(forResource: "ev-chargers", withExtension: "tsv"), let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return parse(text)
    }()

    static func parse(_ text: String) -> [String: ChargerInfo] {
        var out: [String: ChargerInfo] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count > 1 else { continue }
            out[String(f[0])] = ChargerInfo.parse(fields: Array(f.dropFirst()))
        }
        return out
    }
}
