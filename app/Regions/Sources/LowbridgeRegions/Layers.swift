import Foundation

/// NAV-8b: what data layers the hosted manifest offers, and what to tell the user when one is missing. The core (basemap, routing
/// cells, place list) is always required; everything else (`search-us`, address sources, speeds, ...) is optional, so the app works
/// without it and says why a feature is unavailable. Pure logic: the caller supplies the manifest (cached copy, else nil) and the app version.
public struct LayerAvailability: Sendable {
    public enum State: Equatable, Sendable {
        /// No manifest has been read yet (first launch offline): do not claim the layer is missing.
        case unknown
        /// Offered at this version.
        case available(version: String)
        /// The manifest has no such layer (not published yet, or taken away).
        case missing
        /// Offered, but only for a newer app.
        case needsNewerApp(minApp: String)
    }

    public static let searchUS = "search-us"
    public static let territories = "territories"

    public let manifest: WorldManifest?
    public let appVersion: String

    public init(manifest: WorldManifest?, appVersion: String) {
        self.manifest = manifest
        self.appVersion = appVersion
    }

    /// The layers of the manifest. A schema 1 manifest has none; its top-level `search` entry stands for `search-us`.
    public var layers: [WorldManifest.Layer] {
        guard let m = manifest else { return [] }
        var out = m.layers ?? []
        if m.layers == nil || !out.contains(where: { $0.id == Self.searchUS }), let s = m.search {
            out.append(.init(id: Self.searchUS, title: "Search", version: s.version, kind: "search", base: s.index.map { ($0 as NSString).deletingLastPathComponent + "/" },
                             bytes: s.bytes, files: nil, required: false, minApp: nil, credits: nil, dependsOn: nil))
        }
        return out
    }

    public func state(of id: String) -> State {
        guard manifest != nil else { return .unknown }
        guard let l = layers.first(where: { $0.id == id }) else { return .missing }
        if let need = l.minApp, Self.compare(appVersion, need) == .orderedAscending { return .needsNewerApp(minApp: need) }
        return .available(version: l.version)
    }

    public func isAvailable(_ id: String) -> Bool {
        if case .available = state(of: id) { return true }
        return false
    }

    /// What to show when the feature that needs layer `id` cannot run, nil when it can (or when it is not known yet).
    public func message(for id: String) -> String? {
        switch state(of: id) {
        case .available, .unknown: return nil
        case .missing: return Self.missingText[id] ?? "This data is not available yet. Maps and navigation still work."
        case .needsNewerApp: return "This data needs a newer version of Lowbridge. Update the app to use it. Maps and navigation still work."
        }
    }

    static let missingText: [String: String] = [
        searchUS: "Search for the whole United States is not available yet. The map and navigation work: tap the map to choose a place.",
        territories: "Puerto Rico and the US Virgin Islands are not available yet.",
    ]

    /// Credits owed for the layers on offer (the About screen lists them, so removing a source removes its credit).
    public var credits: [String] { layers.flatMap { $0.credits ?? [] } }

    /// Dotted numbers compared part by part, a missing part is 0 (`1.10` is above `1.9`).
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let y = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
