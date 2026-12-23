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
                            Text(arrived ? "Arrived" : p.stopArrival.map { "Stop \($0)" } ?? RoutePanel.distance(p.toStep_m)).font(Theme.Text.distance)
                            Text(arrived ? "You have arrived" : m.instruction).font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true)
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
                    if !arrived {
                        LaneStrip(guidance: m.lane_guidance, distance_m: p.toStep_m)  // lane slot (LB-029)
                        if let h = heads { if h.inStage { LaneNowRow(heads: h) } else { LaneHeadsUpRow(heads: h, isCardManeuver: h.moment.maneuver_index == p.step) } }
                    }
                    if model.rerouting { Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath").font(Theme.Text.secondary) }
                }
                .padding(14)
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
