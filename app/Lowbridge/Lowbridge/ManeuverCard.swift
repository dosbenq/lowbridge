import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// Guidance card at the top of the map (LB-072, canvas 2): the upcoming maneuver with the distance to it, its instruction
/// and road. On the same surface: the lane strip, "Then" when another turn follows closely, and the lane heads-up or the
/// lane to use. The slot under the card stays free for one road warning or coaching card (LB-041). No overhead sign.
/// Updates on every fix from `RouteModel.progress`.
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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("LOOK FOR").font(Theme.Text.minimum.weight(.heavy)).kerning(0.6)
                    Spacer(minLength: 4)
                    if let tag = warning.flatMap({ Self.also($0.chip.kind) }) {  // beside the heading, so the card stays short
                        Label(tag, systemImage: "exclamationmark.triangle.fill").font(Theme.Text.minimum.weight(.bold)).lineLimit(1)
                    }
                }
                Text(line)
                    .font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.lookInk.color)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.lookFill.color, in: .rect(cornerRadius: Theme.Size.cardRadius + 4, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("look-for")
        } else if let w = warning, !vehicle {
            if w.chip.emphasis == .normal && !w.chip.kind.isLimit {  // a limit keeps its line about the vehicle
                WarningRow(warning: w.chip, distance_m: w.selection.distance_m, country: model.country)
            } else {
                RoadWarningSlot(model: model)
            }
        } else if warning == nil {
            SignalAheadPill(model: model)
        }
    }

    private static func also(_ kind: RoadWarning.Kind) -> String? {
        switch kind {
        case .railCrossing: "Railroad crossing"
        case .schoolZone: "School zone: slow down"
        case .calming: "Speed bump: slow down"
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

    /// One blue surface (no frame around it): the turn, then the lanes and what follows.
    @ViewBuilder private var card: some View {
        if let r = model.route, let p = model.progress, !r.maneuvers.isEmpty {
            let i = min(p.step, r.maneuvers.count - 1)
            let m = r.maneuvers[i]
            let arrived = (p.arrived || model.arrivalSession.latched) && !model.routeIsPartial  // NAV-24: stays once reached; NAV-1b: the end of a first stretch is not the end of the trip
            VStack(alignment: .leading, spacing: 0) {
                turn(m, p: p, arrived: arrived)
                extras(r, i: i, p: p, arrived: arrived)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.goFill.color, in: .rect(cornerRadius: Theme.Size.cardRadius + 6, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
        } else {
            Label("Waiting for your location…", systemImage: "location").font(Theme.Text.secondary).padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .drivePanel()
        }
    }

    /// The arrow, the distance and the mute button; under them the instruction, with the road name large and only once.
    private func turn(_ m: Maneuver, p: GuidanceProgress, arrived: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Image(systemName: arrived || p.stopArrival != nil ? "flag.checkered" : m.symbol)
                    .font(.system(size: 40, weight: .bold)).frame(width: 50, height: 44)
                    .accessibilityHidden(true)
                Text(arrived ? "You have arrived" : p.stopArrival.map { "Stop \($0)" } ?? RoutePanel.distance(p.toStep_m))
                    .font(arrived ? Theme.Text.distance : Theme.Text.turnDistance).lineLimit(1).minimumScaleFactor(0.6)
                if !arrived, p.stopArrival == nil, let exit = exitRef(m, step: p.step) { ExitBadge(ref: exit) }
                Spacer(minLength: 0)
                Button { model.voice.muted.toggle() } label: {
                    Image(systemName: model.voice.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.title3).minTap()
                }
                .accessibilityLabel(model.voice.muted ? "Unmute voice prompts" : "Mute voice prompts")
            }
            if !arrived {
                if p.stopArrival == nil { instruction(m) } else { Text(VoicePrompt.arrivalLine(m.instruction)).font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true) }
            }
            if arrived, let s = model.arrivalSession.side {
                Label(ArrivalSide.sentence(s), systemImage: s == .right ? "arrow.turn.up.right" : "arrow.turn.up.left").font(Theme.Text.instruction)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore).accessibilityLabel(ArrivalSide.sentence(s)).accessibilityIdentifier("arrival-side")  // NAV-24 (US-27)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .foregroundStyle(.white)
    }

    /// "Turn right onto" small, "West Main Street" large. An instruction that does not name the road keeps its own words,
    /// with the road large under it.
    @ViewBuilder private func instruction(_ m: Maneuver) -> some View {
        if let range = Self.roadRange(m) {
            let lead = m.instruction[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let rest = m.instruction[range.upperBound...].trimmingCharacters(in: .whitespaces)
            VStack(alignment: .leading, spacing: 0) {
                if !lead.isEmpty { Text(lead).font(Theme.Text.cue) }
                Text(String(m.instruction[range])).font(Theme.Text.turnRoad)
                if !rest.isEmpty { Text(rest).font(Theme.Text.cue) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore).accessibilityLabel(m.instruction)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(m.instruction).font(Theme.Text.instruction)
                if !m.road.isEmpty { Text(m.road).font(Theme.Text.turnRoad) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Where the road's name stands in the instruction, as whole words ("NC 1" is not found in "NC 147").
    private static func roadRange(_ m: Maneuver) -> Range<String.Index>? {
        guard !m.road.isEmpty, let r = m.instruction.range(of: m.road, options: .caseInsensitive) else { return nil }
        let joined = { (c: Character?) in c.map { $0.isLetter || $0.isNumber } ?? false }
        return joined(m.instruction[..<r.lowerBound].last) || joined(m.instruction[r.upperBound...].first) ? nil : r
    }

    /// The freeway exit's number: the maneuver's own, or the lane moment's at this maneuver.
    private func exitRef(_ m: Maneuver, step: Int) -> String? {
        if !m.exit_ref.isEmpty { return m.exit_ref }
        return model.laneMoments.first { $0.kind == "exit" && $0.maneuver_index == step && !$0.exit_ref.isEmpty }?.exit_ref
    }

    /// The lane strip (LB-029), "Then" with the following turn, the lane heads-up and the rerouting line, when there are any.
    @ViewBuilder private func extras(_ r: Route, i: Int, p: GuidanceProgress, arrived: Bool) -> some View {
        let m = r.maneuvers[i]
        let strip = !arrived && m.lane_guidance != nil && p.toStep_m <= LaneStrip.showWithin_m
        let after: Maneuver? = !arrived && p.stopArrival == nil && !model.rerouting && i + 1 < r.maneuvers.count
            && r.maneuvers[i + 1].distance_before_m <= Self.thenWithin_m ? r.maneuvers[i + 1] : nil
        let heads = arrived ? nil : model.laneHeadsUp
        if strip || after != nil || heads != nil || model.rerouting {
            VStack(alignment: .leading, spacing: 6) {
                if strip || after != nil {
                    HStack(spacing: 8) {
                        if strip { LaneStrip(guidance: m.lane_guidance, distance_m: p.toStep_m) }
                        Spacer(minLength: 0)
                        if let n = after { then(n) }
                    }
                }
                if let h = heads { if h.inStage { if model.lanesToMove == nil { LaneNowRow(heads: h) } }  // one lane prompt: the move pill replaces it
                        else { LaneHeadsUpRow(heads: h, isCardManeuver: h.moment.maneuver_index == p.step) } }
                if model.rerouting { Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath").font(Theme.Text.cue).foregroundStyle(.white) }
            }
            .padding(.horizontal, 10).padding(.bottom, 8)
        }
    }

    private static let thenWithin_m = 400.0

    private func then(_ n: Maneuver) -> some View {
        HStack(spacing: 8) {
            Text("Then")
            Image(systemName: n.symbol)
        }
        .font(Theme.Text.cue).foregroundStyle(.white)
        .padding(.horizontal, 12).frame(minHeight: 34)
        .background(Theme.thenFill.color, in: .capsule)
        .accessibilityElement(children: .ignore).accessibilityLabel("Then \(n.instruction)")
    }
}

/// The exit number as on the green freeway sign.
private struct ExitBadge: View {
    var ref: String
    var body: some View {
        Text("EXIT \(ref)").font(Theme.Text.cue).lineLimit(1).fixedSize()
            .foregroundStyle(Theme.signText.color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Theme.signGreen.color, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.signText.color, lineWidth: 1.5))
    }
}

/// An ordinary road warning as one short row. Vehicle limits that are tight, exceeded or routed around keep the full chip.
private struct WarningRow: View {
    var warning: RoadWarning
    var distance_m: Double
    var country: String
    var body: some View {
        let imperial = RoadWarningSettings.imperial(country)
        let title = RoadWarningText.title(warning, imperial: imperial)
        let note = RoadWarningText.note(warning, imperial: imperial)
        HStack(spacing: 10) {
            WarningSign(warning: warning, us: RoadWarningSettings.usStyle(country), imperial: imperial).frame(width: 30, height: 30)
            Text(warning.kind == .curve ? [title, note].compactMap { $0 }.joined(separator: " · ") : title)
                .font(Theme.Text.cue).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Text(distance_m < 15 ? "Now" : RoutePanel.distance(distance_m)).font(Theme.Text.cue.monospacedDigit())
        }
        .padding(.horizontal, 12).frame(minHeight: 46)
        .drivePanel(radius: Theme.Size.cardRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) in \(RoutePanel.distance(distance_m)). \(note ?? "")")
    }
}

extension Theme.Text {
    /// Driving screen: the distance to the turn and the road to turn onto.
    static let turnDistance = Font.system(size: 42, weight: .bold, design: .rounded).monospacedDigit()
    static let turnRoad = Font.system(size: 28, weight: .bold)
    /// The time left in the guidance bar.
    static let timeLeft = Font.system(size: 34, weight: .bold, design: .rounded).monospacedDigit()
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
