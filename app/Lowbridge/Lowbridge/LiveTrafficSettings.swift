import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import Security
import SwiftUI

/// Live traffic (LB-199): the owner's TomTom key in the Keychain, the flow-tile client, the settings section and the credit.
/// Off without a key: no request leaves the device and routes use typical speeds. With a key, flow tiles for the first 40 min of
/// a route are fetched, kept in memory for no longer than their Cache-Control max-age, matched to the graph on the device and
/// passed to the engine for that route only. Nothing from TomTom is written to disk or kept as history.
enum TrafficKey {
    private static let service = "app.lowbridge.traffic", account = "tomtom"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// The saved key, or nil. Read when a route needs traffic; never logged or shown.
    static func read() -> String? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let k = String(data: d, encoding: .utf8), !k.isEmpty else { return nil }
        return k
    }
    static var isSet: Bool { read() != nil }

    /// Saves (replaces) the key: this device only, not synced, not in other devices' backups.
    @discardableResult static func save(_ key: String) -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return false }
        delete()
        var q = query
        q[kSecValueData as String] = Data(k.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func delete() { SecItemDelete(query as CFDictionary) }
}

enum TrafficFeed {
    static let enabledKey = "liveTraffic"  // the toggle; live traffic needs it on and a key saved
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static let automaticKey = "autoFasterRoute"  // off: a faster route found on the way is offered, not taken
    /// The key when live traffic is on, else nil (and then nothing is requested).
    static var activeKey: String? { fixture != nil ? "fixture" : enabled ? TrafficKey.read() : nil }
    /// NAV-2: `-trafficFixture "jam=20:45:35,closure=60:61.5:90"` serves made-up flow tiles on the planned route instead of TomTom's
    /// (no key, no request); see FixtureTraffic. Off unless the launch argument is given.
    static let fixture: FixtureTraffic? = UserDefaults.standard.string(forKey: "trafficFixture").flatMap(FixtureTraffic.Spec.init).map { FixtureTraffic($0) }
    /// The tile client routes use: the fixture's while one is set, else TomTom's.
    static var live: LiveTraffic { fixtureClient ?? shared }
    private static let fixtureClient: LiveTraffic? = fixture.map { LiveTraffic(transport: $0.transport) }

    /// No disk cache, no cookies: the only cache is LiveTraffic's in-memory one, bounded by max-age.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 8; c.httpMaximumConnectionsPerHost = LiveTraffic.parallel
        return URLSession(configuration: c)
    }()
    static let attributes = "tags(road_category,road_subcategory,relative_speed,absolute_speed,openlr,part_of_two_way_road,road_closure)"

    /// One flow tile (TomTom Orbis traffic flow, vector, zoom 12). The key goes in a header, never in the URL; errors carry no URL.
    /// NAV-23: the month's request count is kept across launches; the map stops at 85% of the free allowance, everything at 95%.
    static let shared = LiveTraffic(transport: fetchTile, quota: .persistent())
    @Sendable private static func fetchTile(_ id: TileID, _ key: String) async throws -> (data: Data, cacheControl: String?) {
        let url = URL(string: "https://api.tomtom.com/maps/orbis/traffic/flow/vector/tile/\(id.z)/\(id.x)/\(id.y)?apiVersion=2&attributes=\(attributes)")!
        var req = URLRequest(url: url)
        req.setValue(key, forHTTPHeaderField: "TomTom-Api-Key")
        req.setValue("application/vnd.mapbox-vector-tile", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: req)
        guard let h = resp as? HTTPURLResponse, h.statusCode == 200 else { throw URLError(.badServerResponse) }
        return (data, h.value(forHTTPHeaderField: "Cache-Control"))
    }
}

/// "Traffic © TomTom", shown with any route that used live traffic (TomTom terms: attribution with displayed results).
struct TrafficCredit: View {
    var delay_s: Double?
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "car.2.fill")
            if let d = delay_s, d >= 60 { Text("Includes \(Int((d / 60).rounded())) min of traffic ·") }
            Text("Traffic © TomTom")
        }
        .font(.caption2).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// Settings > Live traffic: the toggle and the owner's key (SecureField, saved to the Keychain; empty until he enters one).
struct LiveTrafficSection: View {
    @AppStorage(TrafficFeed.enabledKey) private var enabled = true
    @AppStorage(TrafficFeed.automaticKey) private var automatic = false
    @State private var entry = ""
    @State private var saved = TrafficKey.isSet

    var body: some View {
        Section("Live traffic") {
            Toggle("Use live traffic", isOn: $enabled)
                .onChange(of: enabled) { if !enabled { Task { await TrafficFeed.shared.clear() } } }
            if saved && enabled {
                Toggle("Switch to faster routes by itself", isOn: $automatic)
                Text("Off: when traffic makes another way faster, you are asked, and no answer keeps your route. A closed road ahead is always routed around.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if saved {
                LabeledContent("TomTom key", value: "Saved on this device")
                Button("Remove key", role: .destructive) { TrafficKey.delete(); saved = false; Task { await TrafficFeed.shared.clear() } }
            } else {
                SecureField("TomTom API key", text: $entry)
                    .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("Save key") { saved = TrafficKey.save(entry); entry = "" }.disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(saved && enabled
                 ? "Routes use live speeds from TomTom for their first 40 minutes. Map tiles of traffic (about 8 km across) are requested with your key, kept in memory only as long as TomTom allows, and never stored. The map also shows slowed roads and closures from these tiles; the ones in view are requested too (each square again every minute while you drive or use the map; none while parked, untouched or in the background, and none once this month's free allowance is nearly used), and the Traffic button on the map turns that off. Without a network, typical speeds are used."
                 : "Off: routes use typical speeds and nothing is sent. Live traffic needs a TomTom API key, stored in this device's Keychain.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
