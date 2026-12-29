import LowbridgeGuidance
import SwiftUI

extension SpeedBadge {
    /// How far over the limit (in the limit's unit) before the speed turns red; the driver sets it in Settings. Default 5.
    static let marginKey = "speedMargin"
    static var margin: Int { UserDefaults.standard.object(forKey: marginKey) as? Int ?? 5 }
}

/// The speed-limit sign with the current GPS speed beside it (LB-040): bottom-left, just above the ETA/End bar, in every
/// mode. US and Canada draw the white rectangle, other countries the red-ringed circle. Draws nothing without a badge
/// (the limit is unknown). Over the limit by the margin, the speed turns red (and says "over" to VoiceOver).
struct SpeedLimitBadge: View {
    var badge: SpeedBadge?

    var body: some View {
        if let b = badge {
            HStack(alignment: .center, spacing: 8) {
                sign(b)
                if let s = b.speed {
                    VStack(spacing: 0) {
                        Text("\(s)").font(Theme.Text.distance).foregroundStyle(b.over ? Theme.stop.color : .primary)
                        Text(b.unit).font(Theme.Text.minimum).foregroundStyle(b.over ? Theme.stop.color : .secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.stop.color, lineWidth: b.over ? 2 : 0))
                }
            }
            .opacity(b.inferred ? 0.6 : 1)  // US-15: a limit carried from the last sign on this road is drawn lighter
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.spoken(b))
            .accessibilityIdentifier("speed-limit-badge")
        }
    }

    /// The sign in words for VoiceOver. Built in steps: Xcode 26 gives up type-checking it as one expression.
    private static func spoken(_ b: SpeedBadge) -> String {
        var words = "Speed limit \(b.limit) \(b.unit == "mph" ? "miles per hour" : "kilometres per hour")"
        if b.conditional { words += ", timed limit" }
        if b.inferred { words += ", estimated, no sign is mapped here" }
        if let speed = b.speed { words += ", you are doing \(speed)" + (b.over ? ", over the limit" : "") }
        return words
    }

    @ViewBuilder private func sign(_ b: SpeedBadge) -> some View {
        switch b.style {
        case .usRectangle:
            VStack(spacing: 0) {
                Text(b.conditional ? "TIMED" : b.inferred ? "EST." : "SPEED").font(.system(size: 11, weight: .bold))
                Text("LIMIT").font(.system(size: 11, weight: .bold))
                Text("\(b.limit)").font(.system(size: 34, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(Theme.limitInk.color)
            .frame(minWidth: 56).padding(.horizontal, 6).padding(.vertical, 4)
            .background(Theme.limitFace.color, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.limitInk.color, lineWidth: 2))
        case .euCircle:
            Text("\(b.limit)").font(.system(size: b.limit > 99 ? 26 : 32, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.limitInk.color)
                .frame(width: 64, height: 64)
                .background(Theme.limitFace.color, in: .circle)
                .overlay(Circle().stroke(Theme.limitRing.color, lineWidth: 7))
                .overlay(alignment: .topTrailing) {
                    if b.conditional { Image(systemName: "clock.fill").font(.system(size: 14)).foregroundStyle(Theme.limitInk.color).padding(3).background(Theme.limitFace.color, in: .circle) }
                }
        }
    }
}
