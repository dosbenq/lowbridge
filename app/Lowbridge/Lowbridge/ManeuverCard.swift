import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// Guidance card at the top of the map (LB-072, canvas 2): the upcoming maneuver with the distance to it, its instruction
/// and road. Below them, one line for what comes next with lanes: the heads-up for the next lane moment while it is far,
/// the lane strip and the lane to use once the lane stage has begun. Both sit inside the card, so the slot under the card
/// stays free for the road-warning chip (LB-041). No overhead sign. Updates on every fix from `RouteModel.progress`.
struct ManeuverCard: View {
    var model: RouteModel

    var body: some View {
        VStack(spacing: 8) {
            card
            secondary
        }
    }

    /// One thing under the card, the most urgent: a truck that will not fit comes on top of anything; then the lane move,
    /// the Look for card (which takes in a crossing or school zone at the same place), the road warning, the next light.
    @ViewBuilder private var secondary: some View {
        let warning = model.roadWarnings.flatMap { s in s.chip.map { (chip: $0, selection: s) } }
        let vehicle = warning.map { $0.chip.emphasis == .tight || $0.chip.emphasis == .exceeded } == true
        if vehicle { RoadWarningSlot(model: model) }
        if let n = model.lanesToMove {  // amber is "act now"; only with a lane the estimate is sure of
            Label(LaneMove.phrase(n), systemImage: n > 0 ? "arrow.right.to.line" : "arrow.left.to.line")
                .font(Theme.Text.instruction.weight(.bold)).foregroundStyle(Theme.lookInk.color)
                .padding(.horizontal, 18).frame(minHeight: Theme.Size.minTap)
                .background(Theme.lookFill.color, in: .capsule)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                .accessibilityIdentifier("move-lanes")
        } else if let line = lookFor {
            VStack(alignment: .leading, spacing: 4) {
                Text("LOOK FOR").font(.system(size: 13, weight: .heavy)).kerning(0.6)
                Text([line, warning.flatMap { Self.also($0.chip.kind) }].compactMap { $0 }.joined(separator: " "))
                    .font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.lookInk.color)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.lookFill.color, in: .rect(cornerRadius: Theme.Size.cardRadius + 4, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("look-for")
        } else if warning != nil && !vehicle {
            RoadWarningSlot(model: model)
        } else if warning == nil {
            SignalAheadPill(model: model)
        }
    }

    private static func also(_ kind: RoadWarning.Kind) -> String? {
        switch kind {
        case .railCrossing: "Railroad crossing too."
        case .schoolZone: "School zone: slow down."
        case .calming: "Speed bump: slow down."
        default: nil
        }
    }

    /// Coached levels only, close to the turn (about 1,000 ft): what to look for there.
    private var lookFor: String? {
        guard model.voice.settings.level.coaches, let r = model.route, let p = model.progress, !p.arrived, !model.arrivalSession.latched,
              p.stopArrival == nil, !model.rerouting, p.step > 0, p.step < r.maneuvers.count, p.toStep_m < 300 else { return nil }
        let m = r.maneuvers[p.step]
        let at = max(r.distance_m - p.remaining_m, 0) + p.toStep_m
        let here = model.roadWarningList.filter { abs($0.at_m - at) < NewDriverCoach.sameJunction_m }
        return Coaching.lookFor(type: m.type, modifier: m.modifier, signal: here.contains { $0.kind == .signals },
                                stop: here.contains { $0.kind == .stop }, giveWay: here.contains { $0.kind == .giveWay },
                                inNYC: Coaching.inNewYorkCity(latitude: m.location.lat, longitude: m.location.lon))
    }

    private var card: some View {
        Group {
            if let r = model.route, let p = model.progress {
                let m = r.maneuvers[min(p.step, r.maneuvers.count - 1)]
                let heads = model.laneHeadsUp
                let arrived = (p.arrived || model.arrivalSession.latched) && model.stretch == nil  // NAV-24: stays once reached; NAV-1b: the end of a first stretch is not the end of the trip
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: arrived || p.stopArrival != nil ? "flag.checkered" : m.symbol).font(.system(size: 40, weight: .semibold)).frame(width: 52, height: 52)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(arrived ? "You have arrived" : p.stopArrival.map { "Stop \($0)" } ?? RoutePanel.distance(p.toStep_m)).font(Theme.Text.distance).lineLimit(1).minimumScaleFactor(0.7)
                            if !arrived { Text(p.stopArrival == nil ? m.instruction : VoicePrompt.arrivalLine(m.instruction)).font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true) }
                            if arrived, let s = model.arrivalSession.side {
                                Label(ArrivalSide.sentence(s), systemImage: s == .right ? "arrow.turn.up.right" : "arrow.turn.up.left").font(Theme.Text.instruction)
                                    .accessibilityElement(children: .ignore).accessibilityLabel(ArrivalSide.sentence(s)).accessibilityIdentifier("arrival-side")  // NAV-24 (US-27)
                            }
                            if !m.road.isEmpty && !arrived { Text(m.road).font(Theme.Text.secondary).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                        Button { model.voice.muted.toggle() } label: {
                            Image(systemName: model.voice.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.title3).minTap()
                        }
                        .accessibilityLabel(model.voice.muted ? "Unmute voice prompts" : "Mute voice prompts")
                    }
                    .padding(12)
                    .foregroundStyle(.white)
                    .environment(\.colorScheme, .dark)  // secondary text stays readable on the blue
                    .background(Theme.goFill.color, in: .rect(cornerRadius: Theme.Size.cardRadius, style: .continuous))
                    if !arrived {
                        LaneStrip(guidance: m.lane_guidance, distance_m: p.toStep_m)  // lane slot (LB-029)
                        if let h = heads { if h.inStage { LaneNowRow(heads: h) } else { LaneHeadsUpRow(heads: h, isCardManeuver: h.moment.maneuver_index == p.step) } }
                    }
                    if model.rerouting { Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath").font(Theme.Text.secondary) }
                }
                .padding(8)
            } else {
                Label("Waiting for your location…", systemImage: "location").font(Theme.Text.secondary).padding(14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .drivePanel()
    }
}

extension Maneuver {
    /// SF Symbol for the turn list and the guidance card.
    var symbol: String {
        switch (type, modifier ?? "") {
        case ("depart", _): return "location.circle"
        case ("arrive", _), ("arrive_waypoint", _): return "flag.checkered"
        case ("roundabout", _): return "arrow.triangle.turn.up.right.circle"
        case (_, "uturn"), ("u_turn", _): return "arrow.uturn.down"
        case (_, "sharp_left"), (_, "left"): return "arrow.turn.up.left"
        case (_, "sharp_right"), (_, "right"): return "arrow.turn.up.right"
        case (_, "slight_left"): return "arrow.up.left"
        case (_, "slight_right"): return "arrow.up.right"
        default: return "arrow.up"
        }
    }
}
