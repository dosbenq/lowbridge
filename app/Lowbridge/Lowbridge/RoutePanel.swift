import LowbridgeEngine
import LowbridgeRegions
import SwiftUI

/// Bottom panel: engine state, errors, route summary and the turn list (tap a turn to zoom to it).
struct RoutePanel: View {
    var model: RouteModel
    @State private var expanded = false  // the turn list; the lane moments (when there are any) come first

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.navigating { guidance } else { VehicleChip(model: model) }
            if model.navigating, model.route?.traffic != nil { TrafficCredit(delay_s: nil) }
            if model.navigating, let m = CorridorPrefetcher.shared.message {  // NAV-5: roads for the rest of the trip
                Label(m, systemImage: "arrow.down.circle").font(Theme.Text.minimum).foregroundStyle(.secondary).accessibilityIdentifier("roads-state")
            }
            if model.navigating, let n = model.trafficNote { Label(n, systemImage: "arrow.triangle.turn.up.right.diamond.fill").font(Theme.Text.secondary) }
            if let r = model.route, !model.navigating {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        let more = model.stretch  // the rest of a long trip is an estimate until it is planned
                        let s = r.duration_s + (more?.rest_s ?? 0)
                        Text((more == nil ? "" : "About ") + Self.duration(s)).font(Theme.Text.sheetTitle)
                        Text("\(Self.distance(r.distance_m + (more?.rest_m ?? 0))) · arrive \(more == nil ? "" : "about ")\(Date().addingTimeInterval(s).formatted(date: .omitted, time: .shortened))")
                            .font(Theme.Text.secondary).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("Start") { model.startNavigation() }.buttonStyle(DriveButtonStyle())
                    Button { model.reset() } label: { Image(systemName: "xmark.circle.fill").minTap() }.foregroundStyle(.secondary).accessibilityLabel("Clear route")
                }
                if let n = model.destinationName { Text("To \(n)").font(.subheadline).lineLimit(1) }
                if model.stretch != nil { Text("You can set off now: the first \(Self.distance(r.distance_m)) are ready.").font(Theme.Text.secondary).accessibilityIdentifier("first-stretch") }
                if !model.searching && model.stretch == nil { SaveTripRow(model: model) }  // NAV-5
                if let c = model.destinationCredit { Text(c).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }  // LB-084
                if let t = r.traffic { TrafficCredit(delay_s: t.delay_s) }  // LB-199: TomTom attribution whenever live traffic was used
                if model.routes.count > 1 && !model.searching { RouteChoices(model: model) }
                if !model.searching && model.stretch == nil { TollCostCard(model: model, route: r) }  // NAV-12
                if !model.searching { stopList(r) }  // folded while searching: results and saved places stay above the keyboard
                ForEach(Array(r.warnings.enumerated()), id: \.offset) { _, w in
                    Label(w.message, systemImage: "exclamationmark.triangle.fill").font(Theme.Text.minimum).foregroundStyle(Theme.act.color)
                }
                RouteWarningSummary(model: model)  // LB-041: signs, crossings and vehicle limits on this route
                if !model.searching {
                    ViewThatFits(in: .vertical) {  // short lists show whole; long ones scroll
                        sheetList(r)
                        ScrollView { sheetList(r) }.frame(maxHeight: 280)
                    }
                }
            }
            if model.busy { HStack { ProgressView(); Text(model.busyNote ?? "Routing…") } }
            if let e = model.error { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.stop.color).font(Theme.Text.secondary) }
            if model.isPreparing { PreparingMap(model: model) }
            else if model.route == nil && !model.busy && model.error == nil { Text(hint).font(.subheadline).foregroundStyle(.secondary) }
            if let t = model.timing { Text(t).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drivePanel()
    }

    /// The lane moments and, folded away by default, the turn list.
    private func sheetList(_ r: Route) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LaneMomentList(model: model)
            DisclosureGroup("Turn by turn", isExpanded: $expanded) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(r.maneuvers.enumerated()), id: \.offset) { _, m in
                        Button { model.focus(m) } label: { TurnRow(m: m) }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .font(.subheadline.weight(.semibold)).tint(.secondary)
        }
    }

    /// Stops in driving order (LB-051): drag the handles to reorder, tap the red circle to remove; the leg time is to that stop.
    @ViewBuilder private func stopList(_ r: Route) -> some View {
        if !model.stops.isEmpty {
            List {
                ForEach(Array(model.stops.enumerated()), id: \.element.id) { i, s in
                    HStack {
                        Text("\(i + 1)").font(.caption.bold()).frame(width: 20, height: 20).background(Theme.act.color, in: .circle).foregroundStyle(Theme.signText.color)
                        Text(s.name).lineLimit(1)
                        Spacer()
                        if let l = r.legs?[safe: i] { Text(Self.duration(l.duration_s)).font(.caption).foregroundStyle(.secondary) }
                    }
                    .listRowBackground(Color.clear)
                }
                .onMove { model.moveStops(from: $0, to: $1) }
                .onDelete { model.removeStops(at: $0) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollDisabled(true)
            .environment(\.editMode, .constant(.active))
            .frame(height: CGFloat(model.stops.count) * 44)
        }
        Button { model.addingStop.toggle() } label: {
            Label(model.addingStop ? "Search or long-press the map for a stop (tap to cancel)" : "Add stop", systemImage: "plus.circle")
        }
        .font(.subheadline)
    }

    /// While navigating: time and distance left, arrival time, and End.
    @ViewBuilder private var guidance: some View {
        HStack(alignment: .center, spacing: 12) {
            if let p = model.progress, let arrival = model.arrival {
                VStack(alignment: .leading, spacing: 0) {
                    TimelineView(.periodic(from: .now, by: 10)) { c in  // ticks between fixes too (LB-053: at least every 30 s)
                        Text(Self.duration(max(arrival.timeIntervalSince(c.date), 0))).font(Theme.Text.sheetTitle)
                    }
                    Text("\(Self.distance(p.remaining_m + (model.stretch?.rest_m ?? 0))) · \(arrival.formatted(date: .omitted, time: .shortened))")
                        .font(Theme.Text.secondary).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button("End") { model.stopNavigation() }.buttonStyle(DriveButtonStyle(fill: Theme.stopFill))
        }
    }

    private var hint: String {
        if WorldCoverage.shared.viewOutside { return OutsideCoverage.hint }  // WW-19
        switch model.engineState {
        case .loading, .preparing: return "Preparing map…"
        case .missing where CellDirections.enabled: return "Search for a place, or long-press the map to set a start and a destination."
        case .missing: return "No road graph: copy north-carolina.graph into Documents (app/scripts/sim_data.sh)."
        case .failed(let m): return "Road graph failed to load: \(m)"
        case .ready(let t):
            let from = model.start != nil ? "Long-press again to set the destination." :
                "Long-press to set a start, again for the destination, or search (start: \(model.here == nil ? "none yet" : "your location"))."
            return "\(from)\nEngine ready: \(t)"
        }
    }

    static func distance(_ m: Double) -> String {
        let mi = m / 1609.344
        return mi < 0.1 ? "\(Int((m * 3.28084 / 10).rounded()) * 10) ft" : String(format: mi < 10 ? "%.1f mi" : "%.0f mi", mi)
    }

    static func duration(_ s: Double) -> String {
        let min = Int((s / 60).rounded())
        return min < 1 ? "< 1 min" : min < 60 ? "\(min) min" : "\(min / 60) h \(min % 60) min"
    }
}

private struct TurnRow: View {
    var m: Maneuver
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: m.symbol).font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.instruction)
                if m.distance_m > 0 { Text(RoutePanel.distance(m.distance_m)).font(.caption).foregroundStyle(.secondary) }
                LaneStrip(guidance: m.lane_guidance)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .contentShape(.rect)
    }
}

/// One card per route (LB-050): time, distance and the difference from the fastest; tap to choose.
private struct RouteChoices: View {
    var model: RouteModel
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(model.routes.enumerated()), id: \.offset) { i, r in
                let extra = Int(((r.duration_s - model.routes[0].duration_s) / 60).rounded())
                Button { model.choose(i) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RoutePanel.duration(r.duration_s)).font(.subheadline.bold())
                        Text(RoutePanel.distance(r.distance_m)).font(.caption)
                        Text(i == 0 ? "Fastest" : "+\(extra) min").font(.caption).foregroundStyle(.secondary)
                        if let t = r.tolls { Text(t.has_toll ? "Tolls" : "No tolls").font(.caption2).foregroundStyle(.secondary) }  // NAV-12
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .background(i == model.selected ? Theme.go.color.opacity(0.18) : Color.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(i == model.selected ? Theme.go.color : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// "Preparing map" while the engine opens the road graph and builds its snap index (seconds in Release, minutes in an
/// unoptimised build). The map stays usable; a route asked for meanwhile starts when this goes away (#182).
struct PreparingMap: View {
    var model: RouteModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if case .preparing(let f) = model.engineState, f > 0 { ProgressView(value: f).frame(maxWidth: 120) } else { ProgressView() }
                Text("Preparing map" + percent).font(.subheadline.weight(.medium))
            }
            Text(model.routeWaiting ? "Your route starts when the map is ready." : "Routing and search along the route are available in a moment.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("preparing-map")
    }
    private var percent: String {
        if case .preparing(let f) = model.engineState, f > 0 { return " \(Int(f * 100))%" }
        return "…"
    }
}
