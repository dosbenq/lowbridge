import LowbridgeGuidance
import SwiftUI

extension SpeedBadge {
    /// How far over the limit (in the limit's unit) before the speed turns red; the driver sets it in About. Default 5.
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
            .accessibilityLabel("Speed limit \(b.limit) \(b.unit == "mph" ? "miles per hour" : "kilometres per hour")"
                                + (b.conditional ? ", timed limit" : "") + (b.inferred ? ", estimated, no sign is mapped here" : "") + (b.speed.map { ", you are doing \($0)" + (b.over ? ", over the limit" : "") } ?? ""))
            .accessibilityIdentifier("speed-limit-badge")
        }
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
