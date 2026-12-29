import LowbridgeGuidance
import SwiftUI

// Free drive (LB-046): with no route, the speed limit badge, the warning chip and curve alerts for the road ahead, read from
// the horizon's most probable path. When it is on is `FreeDriveTrigger` and what it shows is `FreeDriveAlerts`
// (app/Guidance, tested there); `RouteModel.freeDriveFix` feeds them. This file draws the chip, the button and the setting.

enum FreeDriveSettings {
    static let autoKey = "freeDriveAuto"  // Bool, default on
    /// `.bool` reads a launch argument's "NO" too (`-freeDriveAuto NO`); unset means on.
    static var auto: Bool { UserDefaults.standard.object(forKey: autoKey) == nil || UserDefaults.standard.bool(forKey: autoKey) }
}

/// The chip's content: the nearest warning or curve on the main path, and its distance in steps of 5 m.
struct FreeDriveAlert: Equatable {
    var warning: RoadWarning
    var distance_m: Double
}

/// Under the search bar while free drive is on and a warning or curve is in view. The speed limit badge keeps its place
/// bottom-left; this is the same chip the maneuver card carries while navigating.
struct FreeDriveChip: View {
    var model: RouteModel
    var body: some View {
        if let a = model.freeAlert {
            Group {
                if a.warning.kind.isSlowDown { SlowDownRow(warning: a.warning, distance_m: a.distance_m, model: model) }
                else { RoadWarningChip(warning: a.warning, distance_m: a.distance_m, country: model.country) }
            }
            .transition(.opacity)
            .accessibilityIdentifier("free-drive-chip")
        }
    }
}

/// The button: off, "Free drive" starts it; on, it is filled blue and ends it, and the speaker mutes the alerts (the same switch as the
/// guidance card's, saved). Hidden while a route is driven.
struct FreeDriveButton: View {
    var model: RouteModel
    var body: some View {
        if !model.navigating {
            HStack(spacing: 8) {
                Button { withAnimation { model.toggleFreeDrive() } } label: {
                    Label("Free drive", systemImage: model.freeDrive ? "location.north.fill" : "car")
                        .font(Theme.Text.minimum.bold())
                        .padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap)
                        .foregroundStyle(model.freeDrive ? Color.white : Color.primary)
                        .background(model.freeDrive ? Theme.goFill.color : Color.clear, in: .capsule)
                        .background(.regularMaterial, in: .capsule)
                }
                .accessibilityLabel(model.freeDrive ? "Free drive is on. End free drive" : "Start free drive")
                .accessibilityIdentifier("free-drive-button")
                if model.freeDrive {
                    Button { model.voice.muted.toggle() } label: {
                        Image(systemName: model.voice.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").minTap()
                            .background(.regularMaterial, in: .circle)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityLabel(model.voice.muted ? "Unmute alerts" : "Mute alerts")
                    .accessibilityIdentifier("free-drive-mute")
                }
            }
        }
    }
}

/// Settings > Free drive.
struct FreeDriveSettingsSection: View {
    @AppStorage(FreeDriveSettings.autoKey) private var auto = true
    var body: some View {
        Section("Free drive") {
            Toggle("Start when the car moves", isOn: $auto)
            Text("With no route, the speed limit, warnings and curves ahead show on the road you are on, as you drive. It starts after a few seconds above about 11 mph, and ends when a route starts or the car has been stopped for a few minutes. The Free drive button starts it by hand.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
