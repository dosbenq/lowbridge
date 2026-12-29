import ActivityKit
import Foundation

/// The drive's Live Activity: what the app (DriveActivity.swift) sends and the Lock Screen draws (LowbridgeLiveActivity.swift).
/// This file is compiled into both, so it uses nothing of the app's. The words are made in app/Guidance (`LockScreenDirections`).
struct DriveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var symbol: String       // SF Symbol of the turn
        var distance: String     // "" when there is none
        var words: String
        var detail: String       // the side of the street, at the arrival
        var thenSymbol: String
        var thenWords: String    // "" when there is no turn after this one
        var arrival: Date?
        var left: String         // the way still to go
    }
}
