import LowbridgeGuidance
import SwiftUI

extension SpeedBadge {
    /// How far over the limit (in the limit's unit) before the speed turns red; the driver sets it in Settings. Default 5.
    static let marginKey = "speedMargin"
    static var margin: Int { UserDefaults.standard.object(forKey: marginKey) as? Int ?? 5 }
}

/// The driver's speed, with the speed-limit sign beside it where the limit is known (LB-040): bottom-left, just above the
/// ETA/End bar, on a route and in free drive. US and Canada draw the white rectangle, other countries the red-ringed
/// circle. Over the limit by the margin, the speed box turns solid red and reads "OVER" (not color alone).
struct SpeedLimitBadge: View {
    var badge: SpeedBadge?

    var body: some View {
        if let b = badge {
            HStack(alignment: .center, spacing: 8) {
                if let limit = b.limit {
                    sign(b, limit: limit)
                        .opacity(b.inferred ? 0.6 : 1)  // US-15: a limit carried from the last sign on this road is drawn lighter
                }
                if let s = b.speed { readout(s, unit: b.unit, over: b.over) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.spoken(b))
            .accessibilityIdentifier("speed-limit-badge")
        }
    }

    private func readout(_ speed: Int, unit: String, over: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(spacing: 0) {
            Text("\(speed)").font(Theme.Text.distance).foregroundStyle(over ? Color.white : Color.primary)
            Text(over ? "OVER" : unit).font(Theme.Text.minimum.weight(over ? .bold : .regular))
                .foregroundStyle(over ? Color.white : Color.secondary)
        }
        .frame(minWidth: 44)  // one width from 0 to 99, so it does not move as the speed changes
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background {
            if over { shape.fill(Theme.stopFill.color) } else { shape.fill(.regularMaterial) }
        }
    }

    /// The badge in words for VoiceOver. Built in steps: Xcode 26 gives up type-checking it as one expression.
    private static func spoken(_ b: SpeedBadge) -> String {
        let unit = b.unit == "mph" ? "miles per hour" : "kilometres per hour"
        guard let limit = b.limit else { return "Your speed, \(b.speed ?? 0) \(unit)" }
        var words = "Speed limit \(limit) \(unit)"
        if b.conditional { words += ", timed limit" }
        if b.inferred { words += ", estimated, no sign is mapped here" }
        if let speed = b.speed { words += ", you are doing \(speed)" + (b.over ? ", over the limit" : "") }
        return words
    }

    @ViewBuilder private func sign(_ b: SpeedBadge, limit: Int) -> some View {
        switch b.style {
        case .usRectangle:
            VStack(spacing: 0) {
                Text(b.conditional ? "TIMED" : b.inferred ? "EST." : "SPEED").font(.system(size: 11, weight: .bold))
                Text("LIMIT").font(.system(size: 11, weight: .bold))
                Text("\(limit)").font(.system(size: 34, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(Theme.limitInk.color)
            .frame(minWidth: 56).padding(.horizontal, 6).padding(.vertical, 4)
            .background(Theme.limitFace.color, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.limitInk.color, lineWidth: 2))
        case .euCircle:
            Text("\(limit)").font(.system(size: limit > 99 ? 26 : 32, weight: .bold).monospacedDigit())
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
