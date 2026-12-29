import MetricKit
import Observation
import SwiftUI
import UIKit

/// US-43: crash, performance and field diagnostics without tracking.
///
/// No SDK and no network. Crashes and hangs of testers reach Xcode Organizer through Apple's own opt-in reporting (symbolicated there);
/// this file adds what Apple also hands the app itself: MetricKit payloads (a day of metrics, and crash, hang, CPU and disk-write
/// diagnostics) are kept on the device, and Settings > Advanced > Send diagnostics builds one plain-text report the user reads and then shares
/// (or not) through the system share sheet. Nothing leaves the phone unless the user picks a destination there.
///
/// The report is an allowlist, not a scrubbed log: app and system versions, device model, installed data version, a few counters
/// (routes, reroutes, arrivals) and one line per saved MetricKit payload (counts, no stacks, no coordinates). No positions, place
/// names, search text or route geometry exist in it, so none can leak. `Diagnostics.coordinateLike` is the check the tests run
/// over the finished report.
enum Diagnostics {
    /// Counters kept across launches (names fixed in code; values are counts only).
    enum Counter: String, CaseIterable {
        case launches, routesPlanned, navigationsStarted, reroutes, arrivals
        var title: String {
            switch self {
            case .launches: "App launches"
            case .routesPlanned: "Routes planned"
            case .navigationsStarted: "Guidance started"
            case .reroutes: "Reroutes"
            case .arrivals: "Arrivals"
            }
        }
    }

    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "diagnostics", directoryHint: .isDirectory)
    }
    private static var countersURL: URL { folder.appending(path: "counters.json") }
    private static let maxPayloadFiles = 30

    static func count(_ c: Counter) -> Int { counters()[c.rawValue] ?? 0 }

    static func bump(_ c: Counter) {
        var all = counters()
        all[c.rawValue, default: 0] += 1
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(all).write(to: countersURL, options: .atomic)
    }

    private static func counters() -> [String: Int] {
        (try? Data(contentsOf: countersURL)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
    }

    /// Wipes the counters and every saved payload (the "Delete diagnostics" button).
    static func deleteAll() { try? FileManager.default.removeItem(at: folder) }

    // MARK: MetricKit

    /// Called once at launch: counts the launch, subscribes to MetricKit (payloads arrive at most daily, on a later launch) and
    /// starts counting the route model's events.
    @MainActor static func start() {
        bump(.launches)
        MetricKitSink.shared.start()
        RouteWatcher.shared.start()
    }

    fileprivate static func save(_ json: Data, kind: String, stamp: Date) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        let name = "\(kind)-\(f.string(from: stamp).replacingOccurrences(of: ":", with: "")).json"
        try? json.write(to: folder.appending(path: name), options: .atomic)
        let files = payloadFiles()
        for old in files.dropFirst(maxPayloadFiles) { try? FileManager.default.removeItem(at: old) }  // newest first: drop the oldest
    }

    /// Saved payloads, newest first.
    static func payloadFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.lastPathComponent != "counters.json" && $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: the report

    /// One plain-text report. Allowlist only (see the type's comment).
    static func report() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let proc = ProcessInfo.processInfo
        var out = ["Lowbridge diagnostics",
                   "App: \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
                   "System: iOS \(UIDevice.current.systemVersion)",
                   "Device: \(deviceModel())",
                   "Data: \(DataVersion.line)",
                   "Low power mode: \(proc.isLowPowerModeEnabled ? "on" : "off")",
                   "Thermal state: \(["nominal", "fair", "serious", "critical"][min(proc.thermalState.rawValue, 3)])",
                   "", "Counters (this installation)"]
        for c in Counter.allCases { out.append("\(c.title): \(count(c))") }
        let files = payloadFiles()
        out += ["", "Apple MetricKit reports kept on this phone: \(files.count)"]
        for f in files.prefix(10) { out.append(summary(of: f)) }
        out += ["", "Not included: your location, places, searches and routes. Crash details also reach the developer through Apple (Xcode Organizer) if you allow it in Settings > Privacy & Security > Analytics & Improvements."]
        return out.joined(separator: "\n")
    }

    static func deviceModel() -> String {
        if let m = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return m }
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// "diagnostic 2026-12-20: 1 crash, 0 hangs, ..." from a saved payload; counts only, never the call stacks.
    private static func summary(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf: url), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "- \(name): unreadable" }
        if name.hasPrefix("diagnostic") {
            func n(_ k: String) -> Int { (j[k] as? [Any])?.count ?? 0 }
            return "- \(name): \(n("crashDiagnostics")) crashes, \(n("hangDiagnostics")) hangs, \(n("cpuExceptionDiagnostics")) CPU exceptions, \(n("diskWriteExceptionDiagnostics")) disk-write exceptions"
        }
        let mem = ((j["memoryMetrics"] as? [String: Any])?["peakMemoryUsage"]) ?? "?"
        let cpu = ((j["cpuMetrics"] as? [String: Any])?["cumulativeCPUTime"]) ?? "?"
        func whole(_ v: Any) -> String { "\(v)".replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression) }  // no decimals: nothing coordinate-shaped
        return "- \(name): peak memory \(whole(mem)), CPU time \(whole(cpu))"
    }

    /// True when `text` holds something shaped like a coordinate: a decimal number with 4 or more places (a latitude or longitude,
    /// a route point). Version strings and counts never match. The tests run it over the whole report.
    static func coordinateLike(_ text: String) -> Bool {
        text.range(of: #"-?\d{1,3}\.\d{4,}"#, options: .regularExpression) != nil
    }
}

/// Receives Apple's payloads and keeps them as JSON files.
private final class MetricKitSink: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricKitSink()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
        // Payloads queued while the app was not running arrive when the subscriber is added; these are the ones Apple still holds.
        didReceive(MXMetricManager.shared.pastPayloads)
        didReceive(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads { Diagnostics.save(p.jsonRepresentation(), kind: "metrics", stamp: p.timeStampEnd) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads { Diagnostics.save(p.jsonRepresentation(), kind: "diagnostic", stamp: p.timeStampEnd) }
    }
}

/// Counts routes, guidance starts, reroutes and arrivals from the route model's published state (no change to the model).
@MainActor private final class RouteWatcher {
    static let shared = RouteWatcher()
    private var started = false
    private var routeID = 0
    private var navigating = false
    private var arrived = false

    func start() {
        guard !started else { return }
        started = true
        let m = RouteModel.shared
        routeID = m.routeID; navigating = m.navigating
        observe()
    }

    private func observe() {
        let m = RouteModel.shared
        withObservationTracking {
            _ = m.routeID; _ = m.navigating; _ = m.progress?.arrived
        } onChange: { [weak self] in
            Task { @MainActor in self?.changed(); self?.observe() }
        }
    }

    private func changed() {
        let m = RouteModel.shared
        if m.navigating && !navigating { Diagnostics.bump(.navigationsStarted); arrived = false }
        if m.routeID != routeID {
            if m.navigating { Diagnostics.bump(.reroutes) } else if m.route != nil { Diagnostics.bump(.routesPlanned) }
        }
        let a = m.progress?.arrived ?? false
        if a && !arrived { Diagnostics.bump(.arrivals) }
        arrived = a; routeID = m.routeID; navigating = m.navigating
    }
}

/// Settings > Advanced > Diagnostics.
struct DiagnosticsSection: View {
    @State private var confirmDelete = false

    var body: some View {
        Section {
            NavigationLink("Send diagnostics") { DiagnosticsView() }
            Button("Delete diagnostics", role: .destructive) { confirmDelete = true }
        } header: { Text("Diagnostics") } footer: {
            Text("A plain-text report you can read and then share, for example by email. It has no location, places or searches. Nothing is sent unless you choose where in the share sheet.")
        }
        .confirmationDialog("Delete the counters and saved Apple reports on this iPhone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Diagnostics.deleteAll() }
        }
    }
}

struct DiagnosticsView: View {
    @State private var text = Diagnostics.report()

    var body: some View {
        ScrollView {
            Text(text).font(.footnote.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
                .accessibilityIdentifier("diagnosticsReport")
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { ShareLink(item: text, subject: Text("Lowbridge diagnostics")) { Label("Share", systemImage: "square.and.arrow.up") } } }
        .onAppear { text = Diagnostics.report() }
    }
}
