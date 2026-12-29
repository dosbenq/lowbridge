import Foundation
import LowbridgeEngine
import LowbridgeHorizon
import SwiftUI

/// The driver's junction choices (LB-048), in Application Support/driving-history.json: on this device only, left out of
/// backups, never sent anywhere. The logic is in LowbridgeHorizon (tested in CI); this is the app-side glue.
/// The horizon (LB-047) reads `history` when it builds a `Horizon`.
@MainActor
final class DrivingHistoryStore {
    static let shared = DrivingHistoryStore()
    private var storage: DrivingHistoryStorage
    private var recorder = JunctionRecorder()
    var history: DrivingHistory { storage.history }
    /// Bumped by Clear, so that anything worked out from the history is worked out again.
    private(set) var clears = 0
    static let preferKey = "preferUsualRoads"  // Settings, on unless switched off
    private var usual: [String: String]?

    /// The way usually taken at each junction, for route planning (`RouteOptions.usual`); nil when switched off or nothing is learned yet.
    var usualWays: [String: String]? {
        guard UserDefaults.standard.object(forKey: Self.preferKey) as? Bool ?? true else { return nil }
        let ways = usual ?? storage.history.usualWays()
        usual = ways
        return ways.isEmpty ? nil : ways
    }

    private init() {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? URL.documentsDirectory
        storage = DrivingHistoryStorage(file: DrivingHistoryFile(url: dir.appending(path: "driving-history.json")))
    }

    /// The road the matcher put the car on at each fix while guidance runs.
    func observe(edge: Int?, graph: Graph?) {
        guard let graph, !SimDrive.shared.active else { return }  // LB-092: a simulated drive teaches nothing
        let choices = recorder.observe(edge: edge, graph: graph)
        if !choices.isEmpty { usual = nil }
        storage.record(choices)
    }
    /// Writes what was learned (the app goes to the background).
    func flush() { storage.flush() }
    /// Guidance ended: write, and start the next trip fresh.
    func endTrip() { recorder.reset(); storage.flush() }
    func clear() { recorder.reset(); storage.clear(); usual = nil; clears += 1 }
}

extension RouteModel {
    /// What was learned, or whether to use it, changed: plan the route on screen again.
    func replanForHabits() {
        if destination != nil && !navigating { Task { await compute() } }
    }
}

/// Settings > Privacy and history: whether route planning leans to the roads the driver usually takes.
struct UsualRoadsToggle: View {
    @AppStorage(DrivingHistoryStore.preferKey) private var on = true

    var body: some View {
        Toggle("Prefer my usual roads", isOn: $on)
            .accessibilityIdentifier("prefer-usual-roads")
            .onChange(of: on) { RouteModel.shared.replanForHabits() }
        Text("When your usual way is only a few minutes slower, it comes first, with the fastest beside it.")
            .font(.footnote).foregroundStyle(.secondary)
    }
}

/// Settings > Privacy and history: one button, with its own confirmation.
struct ClearDrivingHistoryButton: View {
    @State private var confirm = false

    var body: some View {
        Button("Clear learned turns", role: .destructive) { confirm = true }
            .confirmationDialog("Clear the turns Lowbridge has learned from your driving?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Clear", role: .destructive) { DrivingHistoryStore.shared.clear(); RouteModel.shared.replanForHabits() }
            }
    }
}
