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
                        Text(p.arrived ? "Arrived" : p.stopArrival.map { "Stop \($0)" } ?? RoutePanel.distance(p.toStep_m)).font(.title.bold().monospacedDigit())
                        Text(p.arrived ? "You have arrived" : m.instruction).font(.headline).fixedSize(horizontal: false, vertical: true)
                        if !m.road.isEmpty && !p.arrived { Text(m.road).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    Button { model.voice.muted.toggle() } label: {
                        Image(systemName: model.voice.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.title3).frame(width: 36, height: 36)
                    }
                    .accessibilityLabel(model.voice.muted ? "Unmute voice prompts" : "Mute voice prompts")
                    if !m.exit_ref.isEmpty && !p.arrived {
                        Text("EXIT \(m.exit_ref)").font(.caption.bold()).padding(5).background(.green, in: .rect(cornerRadius: 4)).foregroundStyle(.white)
                    }
                }
                if !p.arrived { LaneStrip(guidance: m.lane_guidance, distance_m: p.toStep_m) }  // lane slot (LB-029)
                if model.rerouting { Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath").font(.subheadline) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
        } else {
            Label("Waiting for your location…", systemImage: "location").padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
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
