import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// The lanes on the approach to a maneuver (route.md `lane_guidance`), left to right, lanes to use highlighted.
/// Shows nothing without lane data, or while the maneuver is more than about 0.5 mi ahead (`distance_m`, when known).
struct LaneStrip: View {
    var guidance: LaneGuidance?
    var distance_m: Double? = nil  // to the maneuver; nil (route overview) always shows
    static let showWithin_m = 805.0

    var body: some View {
        if let g = guidance, (distance_m ?? 0) <= Self.showWithin_m {
            HStack(spacing: 0) {
                ForEach(Array(g.lanes.enumerated()), id: \.offset) { i, lane in
                    if i > 0 { Rectangle().fill(Theme.laneArrow.color.opacity(0.35)).frame(width: 1, height: 22) }
                    LaneArrows(lane: lane).frame(width: Theme.Size.laneCell.width, height: Theme.Size.laneCell.height)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(Theme.lanePanel.color, in: .rect(cornerRadius: 7))
            .accessibilityElement()
            .accessibilityLabel("Use lane \(ListFormatter.localizedString(byJoining: g.lanes.indices.filter { g.lanes[$0].valid }.map { "\($0 + 1)" })) of \(g.lanes.count)")
        }
    }
}

/// One lane: a stem with an arrow per indication; the one this maneuver uses is drawn last and brightest.
struct LaneArrows: View {
    var lane: LaneGuidance.Lane
    var ink = Theme.laneArrow.color
    /// How strong the arrows of a lane not to use are.
    var faded = 0.3
    /// Degrees, 0 up, + right.
    static let angle: [String: Double] = ["through": 0, "none": 0, "slight_left": -45, "left": -90, "sharp_left": -135,
                                          "slight_right": 45, "right": 90, "sharp_right": 135, "merge_to_left": -30, "merge_to_right": 30]

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, mid = w / 2, top = CGPoint(x: mid, y: h * 0.5)
            let active = lane.indications.filter { $0 == lane.active_indication }
            for ind in lane.indications.filter({ $0 != lane.active_indication }) + active {
                var p = Path(), end: CGPoint, dir: CGVector
                p.move(to: CGPoint(x: mid, y: h * 0.95))
                if ind == "reverse" {
                    p.addLine(to: CGPoint(x: mid, y: h * 0.4))
                    p.addQuadCurve(to: CGPoint(x: mid - w * 0.3, y: h * 0.4), control: CGPoint(x: mid - w * 0.15, y: h * 0.05))
                    end = CGPoint(x: mid - w * 0.3, y: h * 0.62); dir = CGVector(dx: 0, dy: 1)
                } else {
                    let a = (Self.angle[ind] ?? 0) * .pi / 180, len = h * 0.36
                    dir = CGVector(dx: sin(a), dy: -cos(a))
                    p.addLine(to: top)
                    end = CGPoint(x: top.x + dir.dx * len, y: top.y + dir.dy * len)
                }
                p.addLine(to: end)
                let c = ink.opacity(ind == lane.active_indication ? 1 : lane.valid ? 0.45 : faded)
                ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                var head = Path()  // triangle with its tip just past the end of the line
                head.move(to: CGPoint(x: end.x + dir.dx * 4, y: end.y + dir.dy * 4))
                head.addLine(to: CGPoint(x: end.x - dir.dx * 3 - dir.dy * 4.5, y: end.y - dir.dy * 3 + dir.dx * 4.5))
                head.addLine(to: CGPoint(x: end.x - dir.dx * 3 + dir.dy * 4.5, y: end.y - dir.dy * 3 - dir.dx * 4.5))
                ctx.fill(head, with: .color(c))
            }
        }
    }
}

/// The header's lane line (app/Guidance `LaneCue`): the words, the lanes left to right, and a second line under them. The lane to
/// be in is on a violet chip, others the turn can use are outlined, a lane the side only is known for has a dashed outline, and a
/// lane to get out of is amber with a cross.
struct LaneCueRow: View {
    var cue: LaneCue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { words(wrap: false); Spacer(minLength: 4); lanes }
                VStack(alignment: .leading, spacing: 6) { words(wrap: true); lanes }
            }
            if let d = cue.detail {
                Text(d).font(Theme.Text.cue).foregroundStyle(Theme.driveHeaderInk.color.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([cue.words ?? spokenCells, cue.detail].compactMap { $0 }.joined(separator: ". "))
        .accessibilityIdentifier("lane-cue")
    }

    @ViewBuilder private func words(wrap: Bool) -> some View {
        if let w = cue.words {
            Text(w).font(Theme.Text.laneWords).foregroundStyle(cue.warns ? Theme.lookFill.color : Theme.driveHeaderInk.color)
                .lineLimit(wrap ? 2 : 1).fixedSize(horizontal: !wrap, vertical: true)
        }
    }

    /// For VoiceOver where the line has no words: which lanes are marked.
    private var spokenCells: String? {
        let marked = cue.cells.indices.filter { cue.cells[$0].use == .take || cue.cells[$0].use == .also }
        return marked.isEmpty ? nil : "Use lane \(ListFormatter.localizedString(byJoining: marked.map { "\($0 + 1)" })) of \(cue.cells.count)"
    }

    @ViewBuilder private var lanes: some View {
        let n = cue.cells.count
        if n > 0 {
            let width: CGFloat = n <= 3 ? 50 : n <= 5 ? 40 : 32
            HStack(spacing: 3) {
                ForEach(Array(cue.cells.enumerated()), id: \.offset) { i, cell in
                    if i > 0 {
                        Divide().stroke(Theme.driveHeaderInk.color.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [3, 4])).frame(width: 2, height: 28)
                    }
                    chip(cell, width: width)
                }
            }
        }
    }

    private func chip(_ cell: LaneCue.Cell, width: CGFloat) -> some View {
        let fill: Color = cell.use == .take ? Theme.driveGlow.color : cell.use == .avoid ? Theme.lookFill.color : .clear
        let ink: Color = cell.use == .take ? Theme.driveHeader.color : cell.use == .avoid ? Theme.lookInk.color
            : cell.use == .other ? Theme.driveLaneIdle.color : Theme.driveHeaderInk.color
        let lane = LaneGuidance.Lane(indications: cell.indications, valid: cell.use == .take || cell.use == .also || cell.use == .likely, preferred: cell.use == .take, active_indication: cell.active)
        return ZStack {
            if cell.indications.isEmpty {  // the map does not say what this lane does
                Capsule().fill(ink).frame(width: 3, height: 18)
            } else {
                LaneArrows(lane: lane, ink: ink, faded: 1).frame(width: 30, height: 34)
            }
        }
        .frame(width: width, height: 42)
        .background(fill, in: .rect(cornerRadius: 11))
        .overlay {
            if cell.use == .also && !cue.warns {
                RoundedRectangle(cornerRadius: 11).stroke(Theme.driveGlow.color, lineWidth: 2)
            } else if cell.use == .likely {
                RoundedRectangle(cornerRadius: 11).stroke(Theme.driveGlow.color, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
        }
        .overlay(alignment: .topTrailing) {
            if cell.use == .avoid {
                Image(systemName: "xmark.circle.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.white, Theme.stop.color).offset(x: 4, y: -4)
            }
        }
    }

    private struct Divide: Shape {
        func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.midX, y: r.minY)); $0.addLine(to: CGPoint(x: r.midX, y: r.maxY)) } }
    }
}
