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

    private init() {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? URL.documentsDirectory
        storage = DrivingHistoryStorage(file: DrivingHistoryFile(url: dir.appending(path: "driving-history.json")))
    }

    /// The road the matcher put the car on at each fix while guidance runs.
    func observe(edge: Int?, graph: Graph?) {
        guard let graph, !SimDrive.shared.active else { return }  // LB-092: a simulated drive teaches nothing
        storage.record(recorder.observe(edge: edge, graph: graph))
    }
    /// Writes what was learned (the app goes to the background).
    func flush() { storage.flush() }
    /// Guidance ended: write, and start the next trip fresh.
    func endTrip() { recorder.reset(); storage.flush() }
    func clear() { recorder.reset(); storage.clear(); clears += 1 }
}

/// Settings > Privacy and history: one button, with its own confirmation.
struct ClearDrivingHistoryButton: View {
    @State private var confirm = false

    var body: some View {
        Button("Clear learned turns", role: .destructive) { confirm = true }
            .confirmationDialog("Clear the turns Lowbridge has learned from your driving?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Clear", role: .destructive) { DrivingHistoryStore.shared.clear() }
            }
    }
}
