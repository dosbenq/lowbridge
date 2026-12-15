import LowbridgeEngine
import SwiftUI

/// Guidance card at the top of the map: the upcoming maneuver with the distance to it, its instruction and road.
/// Updates on every fix from `RouteModel.progress`.
struct ManeuverCard: View {
    var model: RouteModel

    var body: some View {
        if let r = model.route, let p = model.progress {
            let m = r.maneuvers[min(p.step, r.maneuvers.count - 1)]
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: p.arrived || p.stopArrival != nil ? "flag.checkered" : m.symbol).font(.system(size: 40, weight: .semibold)).frame(width: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.arrived ? "Arrived" : p.stopArrival.map { "Stop \($0)" } ?? RoutePanel.distance(p.toStep_m)).font(Theme.Text.distance)
                        Text(p.arrived ? "You have arrived" : m.instruction).font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true)
                        if !m.road.isEmpty && !p.arrived { Text(m.road).font(Theme.Text.secondary).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    Button { model.voice.muted.toggle() } label: {
                        Image(systemName: model.voice.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.title3).minTap()
                    }
                    .accessibilityLabel(model.voice.muted ? "Unmute voice prompts" : "Mute voice prompts")
                    if !m.exit_ref.isEmpty && !p.arrived {
                        Text("EXIT \(m.exit_ref)").font(Theme.Text.cue).padding(6).background(Theme.signGreen.color, in: .rect(cornerRadius: 4)).foregroundStyle(Theme.signText.color)
                    }
                }
                if !p.arrived { LaneStrip(guidance: m.lane_guidance, distance_m: p.toStep_m) }  // lane slot (LB-029)
                if let s = model.laneStage, s.maneuverIndex == p.step {  // LB-068: said with or without lanes drawn (80% rule)
                    Text(s.phrase.prefix(1).uppercased() + s.phrase.dropFirst()).font(Theme.Text.cue)
                }
                if model.rerouting { Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath").font(Theme.Text.secondary) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: Theme.Size.cardRadius))
        } else {
            Label("Waiting for your location…", systemImage: "location").padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: .rect(cornerRadius: Theme.Size.cardRadius))
        }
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
