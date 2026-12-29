import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// NAV-22 (US-31): the route-choice block of the route panel: when to leave, the avoid chips, one card per route and, under them, the
/// tags and the plain sentence for the chosen one. RoutePanel only calls `RouteChoiceBlock(model:)`.
struct RouteChoiceBlock: View {
    var model: RouteModel

    var body: some View {
        let facts = model.choiceFacts()
        let fastest = RouteChoice.fastestIndex(facts)
        let tags = RouteChoice.tags(facts, isTruck: model.vehicle.kind != .car)
        VStack(alignment: .leading, spacing: 8) {
            DepartRow(model: model)
            if let n = model.timingNote {
                Text(n).font(Theme.Text.minimum).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("timing-note")
            }
            if model.routes.count > 1 {
                HStack(spacing: 8) {
                    ForEach(Array(model.routes.enumerated()), id: \.offset) { i, r in
                        RouteCard(model: model, index: i, route: r, fastest: fastest)
                    }
                }
            }
            if model.routes.indices.contains(model.selected), facts.indices.contains(model.selected) {
                let i = model.selected
                // "No tolls" is said once, on the toll line in the details; "Fastest" is already on the card or in the sentence
                let t = (tags[safe: i] ?? []).filter { $0 != "No tolls" && !($0 == "Fastest" && (model.routes.count > 1 || model.calmTradeoff != nil)) }
                if !t.isEmpty { FlowTags(tags: t).accessibilityIdentifier("route-tags") }
                // the sentence must agree with the minutes on the cards: the calm one compares with the other card, the rest with the fastest
                let other = i == 0 && model.calmTradeoff?.chosen == "calm" ? 1 : fastest
                let sentence = Self.why(model.calmTradeoff, i) ?? usualNote(i) ?? RouteChoice.why(facts, i)
                // where the route was changed to avoid hard lefts, the row below says why this one and what it costs
                let rowSaysWhy: Bool = i == 0 && model.routes.first?.lefts?.chosen == "changed" && model.calmTradeoff?.chosen != "calm"
                if !rowSaysWhy {
                    Text(Self.matching(sentence, facts.indices.contains(other) ? Self.minutes(facts[i].duration_s) - Self.minutes(facts[other].duration_s) : nil)).font(.subheadline).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("route-why")
                }
                if let note = leftNote(i) { HardLeftRow(note: note) }
                if let curb = model.routes[i].curb { CurbRow(extra_s: curb.extra_s) }
            }
        }
    }

    /// The usual way: said as such, with what it costs in the minutes the cards show.
    private func usualNote(_ i: Int) -> String? {
        guard i == 0, model.routes.count > 1, model.routes[0].usual != nil else { return nil }
        let more = Self.minutes(model.routes[0].duration_s) - Self.minutes(model.routes[1].duration_s)
        return more > 0 ? "Your usual way, \(more) min longer than the fastest." : "Your usual way, about the same time as the fastest."
    }

    /// "Avoid hard lefts": what the selected route keeps and what the switch cost, with the minutes the cards show.
    private func leftNote(_ i: Int) -> HardLeftNote? {
        let first = i == 0 ? model.routes.first : nil
        let added = first.flatMap { f in model.routes.count > 1 ? Self.minutes(f.duration_s) - Self.minutes(model.routes[1].duration_s) : nil }
        return HardLeftNote(route: model.routes[i], tradeoff: first?.lefts, addedMinutes: added)
    }

    /// Whole minutes, rounded as `RoutePanel.duration` shows them.
    static func minutes(_ s: Double) -> Int { Int((s / 60).rounded()) }

    /// The engine rounds the difference, the cards round each time: say the difference of what the cards show.
    static func matching(_ sentence: String, _ diff: Int?) -> String {
        guard let diff, let r = sentence.range(of: "About the same time|[0-9]+ min (slower|longer)", options: .regularExpression) else { return sentence }
        let word = sentence[r].hasSuffix("longer") || sentence.hasPrefix("Easier roads") ? "longer" : "slower"
        return sentence.replacingCharacters(in: r, with: diff <= 0 ? "About the same time" : "\(diff) min \(word)")
    }

    /// Beginner (#385): what the calmer route costs and saves, in measured numbers only, or why there is no calmer one.
    static func why(_ t: CalmTradeoff?, _ index: Int) -> String? {
        guard let t, index == 0 else { return nil }
        if t.chosen == "calm" { return "Easier roads: " + t.summary }
        switch t.reason {
        case "already_calm": return "Fastest, and it has no hard turns."
        case "no_calmer_route": return "Fastest. No route with fewer hard turns was found."
        case "over_cap": return "Fastest. Routes with fewer hard turns take much longer."
        case "too_long": return "Fastest. Easier roads are not worked out for a trip this long."
        case "low_memory": return "Fastest. Not enough free memory to look for easier roads on this trip."
        default: return nil
        }
    }
}

/// One card per route, side by side: the time large, then distance, arrival and how it differs from the fastest; tap to choose.
private struct RouteCard: View {
    var model: RouteModel
    let index: Int
    let route: Route
    let fastest: Int
    /// The card's last line: why this route is offered, or how it differs from the fastest.
    private func label(extra: Int) -> String {
        if index == 0 && model.calmTradeoff?.chosen == "calm" { return "Easier roads" }
        if index == 0 && route.lefts?.chosen == "changed" { return "Fewer hard lefts" }
        if index == 0 && route.usual != nil { return "Your usual way" }
        if index == fastest { return "Fastest" }
        return extra > 0 ? "+\(extra) min" : "Same time"
    }

    var body: some View {
        let on = index == model.selected
        let narrow = model.routes.count > 2  // three or four cards: no room for the tick or the arrival time beside the rest
        let extra = RouteChoiceBlock.minutes(route.duration_s) - RouteChoiceBlock.minutes(model.routes[safe: fastest]?.duration_s ?? route.duration_s)
        let kind = label(extra: extra)
        Button { model.choose(index); model.fitChoices() } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(RoutePanel.duration(route.duration_s)).font(Theme.Text.cardTime).lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(on ? Theme.go.color : .primary)
                    Spacer(minLength: 0)
                    if on, !narrow { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.go.color).accessibilityHidden(true) }
                }
                Text(narrow ? RoutePanel.distance(route.distance_m) : "\(RoutePanel.distance(route.distance_m)) · \(model.arrival(of: route).formatted(date: .omitted, time: .shortened))").font(.caption).lineLimit(1)
                Text(kind).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(narrow ? 8 : 10)
            .background(on ? Theme.go.color.opacity(0.1) : .clear, in: .rect(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(on ? Theme.go.color : Theme.panelStroke.color, lineWidth: on ? 2 : 1.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("route-card-\(index)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One quiet line, only when the end of the route was changed (`CurbArrivalNote`): without it the way round the block looks like a mistake.
struct CurbRow: View {
    var extra_s: Double
    var body: some View {
        Text(CurbArrivalNote.text(extra_s: extra_s))
            .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("curb-side")
    }
}

/// "Avoid hard lefts" (`HardLeftNote`, app/Guidance): what was avoided and at what cost, and any that stay, named before Start.
struct HardLeftRow: View {
    var note: HardLeftNote
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: note.clear ? "arrow.turn.up.left" : "exclamationmark.triangle.fill").font(.headline)
                .foregroundStyle(note.clear ? Theme.go.color : Theme.act.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(note.title).font(Theme.Text.tile)
                ForEach(Array(note.turns.enumerated()), id: \.offset) { _, t in Text(t).font(.subheadline.weight(.semibold)) }
                Text(note.text).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.panelInset.color, in: .rect(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hard-lefts")
    }
}

/// The hard moment of the route, before Start (`HardMoment`, app/Guidance): a small sketch of which side it leaves on, and two lines.
struct HardMomentRow: View {
    var moment: HardMoment
    var body: some View {
        HStack(spacing: 12) {
            sketch.frame(width: 64, height: 58).background(Theme.panelInset.color, in: .rect(cornerRadius: 14, style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(moment.title).font(Theme.Text.tile)
                Text(moment.text(distance: RoutePanel.distance(moment.after_m))).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hard-moment")
    }

    /// A schematic, not the road's shape: the road, and the violet way off it on the side the lanes say.
    private var sketch: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, left = moment.side == "left"
            let x = { (share: Double) in w * (left ? 1 - share : share) }
            var road = Path()
            road.addRect(CGRect(x: w * 0.22, y: 0, width: w * 0.56, height: h))
            ctx.fill(road, with: .color(Theme.laneAsphalt.color))
            var dashes = Path()  // the lane line beside the one to be in
            dashes.move(to: CGPoint(x: x(0.45), y: 0)); dashes.addLine(to: CGPoint(x: x(0.45), y: h))
            ctx.stroke(dashes, with: .color(Theme.laneMarking.color), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
            var way = Path()
            way.move(to: CGPoint(x: x(0.57), y: h * 0.96))
            way.addLine(to: CGPoint(x: x(0.57), y: h * 0.62))
            if moment.side == "middle" { way.addLine(to: CGPoint(x: x(0.57), y: h * 0.16)) }
            else { way.addQuadCurve(to: CGPoint(x: x(0.88), y: h * 0.18), control: CGPoint(x: x(0.57), y: h * 0.32)) }
            ctx.stroke(way, with: .color(Theme.go.color), style: StrokeStyle(lineWidth: 15, lineCap: .round, lineJoin: .round))
            // the white arrow inside the violet way, pointing the way it goes
            var arrow = Path()
            let tip: CGPoint, back: CGVector
            arrow.move(to: CGPoint(x: x(0.57), y: h * 0.84))
            arrow.addLine(to: CGPoint(x: x(0.57), y: h * 0.62))
            if moment.side == "middle" { tip = CGPoint(x: x(0.57), y: h * 0.24); back = CGVector(dx: 0, dy: 1); arrow.addLine(to: tip) }
            else {
                tip = CGPoint(x: x(0.82), y: h * 0.25)
                let control = CGPoint(x: x(0.59), y: h * 0.34)
                arrow.addQuadCurve(to: tip, control: control)
                let d = CGVector(dx: control.x - tip.x, dy: control.y - tip.y), l = max(hypot(d.dx, d.dy), 1)
                back = CGVector(dx: d.dx / l, dy: d.dy / l)
            }
            for turn in [0.7, -0.7] {  // the two strokes of the head, 40 degrees either side of the way back
                let c = cos(turn), s = sin(turn)
                arrow.move(to: tip)
                arrow.addLine(to: CGPoint(x: tip.x + 9 * (back.dx * c - back.dy * s), y: tip.y + 9 * (back.dx * s + back.dy * c)))
            }
            ctx.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Wrapping row of small labels.
private struct FlowTags: View {
    let tags: [String]
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { t in
                Text(t).font(Theme.Text.minimum.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.14), in: .capsule)
            }
        }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x = 0.0, y = 0.0, row = 0.0, maxX = 0.0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += row + spacing; row = 0 }
            x += z.width + spacing; row = max(row, z.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxX, height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row = 0.0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > b.minX, x + z.width > b.maxX { x = b.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += z.width + spacing; row = max(row, z.height)
        }
    }
}

/// "Leave now" (or the chosen time) with the picker, and chips for highways and ferries (tolls have their own switch on the card below).
struct DepartRow: View {
    var model: RouteModel
    @State private var picking = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { picking = true } label: {
                    Label(model.tripTime.label, systemImage: model.tripTime.isNow ? "clock" : "clock.fill").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10).frame(minHeight: Theme.Size.minTap - 8)
                        .background(model.tripTime.isNow ? Color.secondary.opacity(0.14) : Theme.go.color.opacity(0.2), in: .capsule)
                }
                .buttonStyle(.plain).accessibilityIdentifier("depart-button")
                chip("Avoid hard lefts", on: Bindable(model).avoid.hardLefts, id: "avoid-lefts-chip")
                chip("Avoid highways", on: Bindable(model).avoid.highways, id: "avoid-highways-chip")
                chip("Avoid ferries", on: Bindable(model).avoid.ferries, id: "avoid-ferries-chip")
            }
        }
        .sheet(isPresented: $picking) { DepartSheet(model: model) }
    }

    private func chip(_ title: String, on: Binding<Bool>, id: String) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(title).font(.subheadline).padding(.horizontal, 10).frame(minHeight: Theme.Size.minTap - 8)
                .background(on.wrappedValue ? Theme.go.color.opacity(0.2) : Color.secondary.opacity(0.14), in: .capsule)
                .overlay(Capsule().stroke(on.wrappedValue ? Theme.go.color : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain).accessibilityIdentifier(id).accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
}

/// Leave now, depart at, or arrive by, with a date and time wheel. Arrive-by finds the departure that fits (RouteModel+Timing).
struct DepartSheet: View {
    var model: RouteModel
    @Environment(\.dismiss) private var dismiss
    private enum Mode: String, CaseIterable { case now = "Leave now", depart = "Depart at", arrive = "Arrive by" }
    @State private var mode = Mode.now
    @State private var date = Date().addingTimeInterval(3600)

    var body: some View {
        NavigationStack {
            Form {
                Picker("When", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).accessibilityIdentifier("depart-mode")
                if mode != .now {
                    DatePicker("Time", selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.graphical)
                    Text(mode == .arrive ? "Lowbridge looks for the time to leave so you arrive by then." : "Arrival times are shifted to this departure. Trip duration does not yet change with the hour of day.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("When").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { apply(); dismiss() }.accessibilityIdentifier("depart-done") } }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            switch model.tripTime {
            case .now: mode = .now
            case .departAt(let d): mode = .depart; date = d
            case .arriveBy(let d): mode = .arrive; date = d
            }
        }
    }

    private func apply() {
        switch mode {
        case .now: model.tripTime = .now
        case .depart: model.tripTime = .departAt(date)
        case .arrive: model.tripTime = .arriveBy(date)
        }
    }
}

extension RouteModel {
    /// The time on each route's own stretch of the map, while one is being chosen. A long trip's first stretch has none: its time is
    /// only part of the trip.
    var timeLabels: [MapView.TimeLabel] {
        guard !navigating, !searching, stretch == nil, let chosen = route else { return [] }
        let shown = routes.indices.contains(selected) ? routes : [chosen]
        let index = routes.indices.contains(selected) ? selected : 0
        let key = "\(routeID)-\(index)-" + shown.map { "\(Int($0.duration_s))" }.joined(separator: ",")
        if TimeLabelCache.key == key { return TimeLabelCache.labels }
        let lines = shown.map(\.geometry.coordinates)
        TimeLabelCache.labels = zip(lines.indices, RouteLabel.points(lines)).compactMap { i, place in
            place.map {
                MapView.TimeLabel(index: i, coordinate: CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]),
                                  text: RoutePanel.duration(shown[i].duration_s), selected: i == index)
            }
        }
        TimeLabelCache.key = key
        return TimeLabelCache.labels
    }
}

@MainActor private enum TimeLabelCache {
    static var key = "", labels: [MapView.TimeLabel] = []
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
