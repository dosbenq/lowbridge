import ActivityKit
import SwiftUI
import WidgetKit

/// The next turn on the Lock Screen and in the Dynamic Island, in the colors of the driving header (Theme.swift `driveHeader`,
/// `driveHeaderInk`, `driveGlow`, night values). Nothing to press and nothing to choose: a tap opens the app. It only draws what the
/// app sends; it has no location and no network. When the app stops sending (closed, or without fixes) it says so.
@main
struct LowbridgeWidgets: WidgetBundle {
    var body: some Widget { DriveLiveActivity() }
}

private enum Ink {
    static let ground = Color(red: 16 / 255, green: 19 / 255, blue: 43 / 255)
    static let text = Color(red: 227 / 255, green: 228 / 255, blue: 250 / 255)
    static let glow = Color(red: 170 / 255, green: 164 / 255, blue: 255 / 255)
    static let stale = "Not updating. Open Lowbridge."
}

struct DriveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriveActivityAttributes.self) { context in
            LockScreen(state: context.state, stale: context.isStale)
                .activityBackgroundTint(Ink.ground)
                .activitySystemActionForegroundColor(Ink.text)
        } dynamicIsland: { context in
            let s = context.state, stale = context.isStale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Arrow(symbol: s.symbol, size: 34).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !stale { Text(s.distance).font(.title2.weight(.bold)).monospacedDigit().lineLimit(1).padding(.trailing, 4) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Words(state: s)
                        BottomLine(state: s, stale: stale)
                    }
                    .foregroundStyle(Ink.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Arrow(symbol: s.symbol, size: 17).accessibilityLabel(s.words)
            } compactTrailing: {
                Text(stale ? "" : s.distance).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).foregroundStyle(Ink.text)
            } minimal: {
                Arrow(symbol: s.symbol, size: 15).accessibilityLabel(s.words)
            }
            .keylineTint(Ink.glow)
        }
    }
}

/// The arrow, the distance large and the road; under them the turn after it and the arrival time.
private struct LockScreen: View {
    var state: DriveActivityAttributes.ContentState
    var stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Arrow(symbol: state.symbol, size: 42).frame(width: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    if !stale && !state.distance.isEmpty {
                        Text(state.distance).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1)
                    }
                    Words(state: state)
                }
                Spacer(minLength: 0)
            }
            BottomLine(state: state, stale: stale)
        }
        .foregroundStyle(Ink.text)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

private struct Arrow: View {
    var symbol: String
    var size: CGFloat
    var body: some View { Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(Ink.glow) }
}

private struct Words: View {
    var state: DriveActivityAttributes.ContentState
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.words).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            if !state.detail.isEmpty { Text(state.detail).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8) }
        }
    }
}

/// "Then ↰ Left on Oak Street" and "Arrive 4:35 PM · 12 mi".
private struct BottomLine: View {
    var state: DriveActivityAttributes.ContentState
    var stale: Bool

    var body: some View {
        if stale {
            Text(Ink.stale).font(.subheadline.weight(.semibold)).foregroundStyle(Ink.glow)
        } else if !state.thenWords.isEmpty || state.arrival != nil {
            HStack(spacing: 6) {
                if !state.thenWords.isEmpty {
                    Text("Then").fontWeight(.bold)
                    Image(systemName: state.thenSymbol).accessibilityHidden(true)
                    Text(state.thenWords).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let arrival = state.arrival {
                    // the time first to keep its room; the way left only where there is no next turn to show
                    Text(arrival, style: .time).fontWeight(.semibold).monospacedDigit().lineLimit(1).fixedSize()
                        .accessibilityLabel("Arrive \(arrival.formatted(date: .omitted, time: .shortened))")
                    if state.thenWords.isEmpty && !state.left.isEmpty { Text("· \(state.left) left").lineLimit(1).fixedSize() }
                }
            }
            .font(.subheadline)
        }
    }
}
