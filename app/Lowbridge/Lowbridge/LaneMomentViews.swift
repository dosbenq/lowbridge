import CoreLocation
import LowbridgeEngine
import SwiftUI

/// Lane moments in the route response (route.md "Lane moments", LB-067), as the overview and cruise screens show them.
extension RouteModel {
    var laneMoments: [LaneMoment] { route?.lane_moments ?? [] }

    /// Numbered pins for the overview map; none while driving (the card carries the next one).
    var momentPins: [(coord: CLLocationCoordinate2D, n: Int)] {
        // on the preview only, and not on a long trip: zoomed out that far the numbers pile up on each other (the list keeps them all)
        navigating || (route?.distance_m ?? 0) > 100 * 1609.344 ? [] : laneMoments.enumerated().map { (CLLocationCoordinate2D(latitude: $1.location.lat, longitude: $1.location.lon), $0 + 1) }
    }

    /// The next moment ahead while navigating, and whether its lane stage has begun.
    var laneHeadsUp: LaneHeadsUp? {
        guard let r = route, let p = progress, !p.arrived else { return nil }
        return LaneHeadsUp.next(route: r, step: p.step, toStep_m: p.toStep_m)
    }
}

extension LaneMoment {
    /// "Exit 4A to W Chapel Hill St", "Fork onto I-40 E" (the maneuver's own instruction reads better where the card has it).
    func title(in route: Route?) -> String {
        if let m = route?.maneuvers[safe: maneuver_index], !m.instruction.isEmpty { return m.instruction }
        return title
    }
    var title: String {
        let ref = exit_ref.isEmpty ? "" : " \(exit_ref)"
        switch kind {
        case "exit": return road.isEmpty ? "Exit\(ref)" : "Exit\(ref) to \(road)"
        default: return road.isEmpty ? "Fork" : "Fork onto \(road)"
        }
    }
    /// "Right lane from 0.5 mi", sentence case.
    /// "exit 4A", "fork onto I-40 E": short enough for the heads-up line.
    var shortName: String {
        switch kind {
        case "exit": return exit_ref.isEmpty ? "exit" : "exit \(exit_ref)"
        default: return road.isEmpty ? "fork" : "fork onto \(road)"
        }
    }
    var sentence: String { phrase.prefix(1).uppercased() + phrase.dropFirst() }
}

/// The numbered amber circle (the same number is on the map pin).
struct MomentNumber: View {
    var n: Int
    var body: some View {
        Text("\(n)").font(.system(size: 14, weight: .bold))
            .foregroundStyle(Theme.pinText.color)
            .frame(width: 28, height: 28).background(Theme.act.color, in: .circle)
            .accessibilityHidden(true)
    }
}

/// One cell per lane, the lanes to be in filled blue, with the arrow each lane carries (from the maneuver's `lane_guidance`).
struct LaneRuler: View {
    var count: Int
    var target: [Int]
    var guidance: LaneGuidance?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                let on = target.contains(i)
                Image(systemName: Self.symbol(guidance.flatMap { $0.lanes.indices.contains(i) ? $0.lanes[i] : nil }))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(on ? Color.white : Theme.rulerArrow.color)
                    .frame(width: 26, height: 30)
                    .background(on ? Theme.goFill.color : Theme.rulerCell.color, in: .rect(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(on ? Theme.rulerTargetStroke.color : Theme.rulerCellStroke.color, lineWidth: 1))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Lane \(ListFormatter.localizedString(byJoining: target.map { "\($0 + 1)" })) of \(count)")
    }

    private static func symbol(_ lane: LaneGuidance.Lane?) -> String {
        switch lane?.active_indication ?? lane?.indications.first ?? "through" {
        case "left", "sharp_left": return "arrow.turn.up.left"
        case "right", "sharp_right": return "arrow.turn.up.right"
        case "slight_left", "merge_to_left": return "arrow.up.left"
        case "slight_right", "merge_to_right": return "arrow.up.right"
        case "reverse": return "arrow.uturn.down"
        default: return "arrow.up"
        }
    }
}

/// "LANE MOMENTS ON THIS ROUTE" in the route sheet: freeway exits and forks, in route order. Hidden without any.
struct LaneMomentList: View {
    var model: RouteModel

    var body: some View {
        let moments = model.laneMoments
        if let r = model.route, !moments.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("LANE MOMENTS ON THIS ROUTE").font(Theme.Text.minimum.weight(.bold)).tracking(0.8).foregroundStyle(.secondary).padding(.bottom, 4)
                ForEach(Array(moments.enumerated()), id: \.offset) { i, m in
                    Divider()
                    Button { if r.maneuvers.indices.contains(m.maneuver_index) { model.focus(r.maneuvers[m.maneuver_index]) } } label: {
                        HStack(spacing: 12) {
                            MomentNumber(n: i + 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title(in: r)).font(.system(size: 16, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                Text(m.sentence).font(Theme.Text.minimum).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            LaneRuler(count: m.lane_count, target: m.target_lanes,
                                      guidance: r.maneuvers.indices.contains(m.maneuver_index) ? r.maneuvers[m.maneuver_index].lane_guidance : nil)
                        }
                        .padding(.vertical, 10).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// The cruise heads-up inside the maneuver card: "Next: exit 4A in 2.4 mi. Right lane from 0.5 mi before."
struct LaneHeadsUpRow: View {
    var heads: LaneHeadsUp
    var isCardManeuver = false  // the card above already names this maneuver and its distance
    private var text: String {
        isCardManeuver ? "\(heads.moment.sentence) before the \(heads.moment.kind == "exit" ? "exit" : "fork")."
            : "Next: \(heads.moment.shortName) in \(RoutePanel.distance(heads.distance_m)). \(heads.moment.sentence) before."
    }
    var body: some View {
        HStack(spacing: 12) {
            MomentNumber(n: heads.number)
            Text(text)
                .font(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.panelInset.color, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// Inside the lane window the card says which lane to be in. The app has no lane estimate yet (LB-069 feeds it later), so
/// `laneDisplay` gets nil and answers "no lanes, say the phrase", as the concept's 80% rule requires.
struct LaneNowRow: View {
    var heads: LaneHeadsUp
    /// "Exit 4A uses the right lane" from the phrase "right lane from 0.5 mi".
    static func sentence(_ m: LaneMoment, _ phrase: String) -> String {
        let lanes = phrase.components(separatedBy: " from ").first ?? phrase
        let what = m.kind == "exit" ? (m.exit_ref.isEmpty ? "The exit" : "Exit \(m.exit_ref)") : "The fork"
        return "\(what) uses the \(lanes)"
    }
    var body: some View {
        if case .spokenOnly(let phrase) = laneDisplay(heads.moment, confidence: nil) {
            HStack(spacing: 6) {
                if let arrow { Image(systemName: arrow).accessibilityHidden(true) }
                Text(Self.sentence(heads.moment, phrase)).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.Text.cue).foregroundStyle(Theme.lookInk.color)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Theme.lookFill.color, in: .capsule)
            .accessibilityElement(children: .combine)
        }
    }
    /// Points to the side to be on; none for the middle lanes.
    private var arrow: String? {
        switch heads.moment.side {
        case "left": "arrow.up.left"
        case "right": "arrow.up.right"
        default: nil
        }
    }
}

extension Array {
    fileprivate subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
