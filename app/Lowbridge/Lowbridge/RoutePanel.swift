import LowbridgeEngine
import LowbridgeGuidance
import LowbridgeRegions
import SwiftUI

/// Bottom panel while there is no route yet (engine state, errors), and the bar of a drive. A route before you set off is `RouteSheet`.
struct RoutePanel: View {
    var model: RouteModel
    @State private var alongOpen = false  // NAV-25: the "Along your route" sheet

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.navigating && model.route == nil && (model.destination != nil || model.busy || model.error != nil) { pendingHeader }
            if model.navigating { if model.arrivalSession.latched { ArrivalPanel(model: model) } else { guidance } }
            else if model.route == nil { VehicleChip(model: model) }
            // A request that is slow or has failed always has a way out: try it again, or clear it and go back to Home.
            if !model.navigating && model.route == nil && (model.destination != nil || model.busy || model.error != nil) {
                HStack(spacing: 8) {
                    Text(model.destinationName.map { "To \($0)" } ?? "Route").font(Theme.Text.heading).lineLimit(1)
                    Spacer(minLength: 4)
                    if model.error != nil && model.destination != nil {
                        Button("Try again") { Task { await model.compute() } }.font(Theme.Text.secondary.weight(.semibold)).accessibilityIdentifier("route-retry")
                    }
                    Button { model.reset() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }.foregroundStyle(.secondary).accessibilityLabel("Clear route")
                }
            }
            if !model.navigating && model.route == nil { ParkedCarRow(model: model) }  // NAV-24: where the car is
            if model.navigating, model.route?.traffic != nil { TrafficCredit(delay_s: nil) }
            if model.navigating, !model.arrivalSession.latched, model.stretch == nil, let m = roadsProblem {  // NAV-5: roads for the rest of the trip
                Label(m, systemImage: "arrow.down.circle").font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).accessibilityIdentifier("roads-state")
            }
            if model.navigating, let n = model.trafficNote { Label(n, systemImage: "arrow.triangle.turn.up.right.diamond.fill").font(Theme.Text.secondary) }
            if model.navigating, let n = model.stretchNote {  // NAV-1b: this is not the whole trip yet
                Label { Text(n).fixedSize(horizontal: false, vertical: true) } icon: {
                    if model.stretch?.state == .planning { ProgressView() } else { Image(systemName: model.stretch?.state == .waiting ? "checkmark.circle" : "exclamationmark.triangle.fill") }
                }
                .font(Theme.Text.secondary).accessibilityIdentifier("trip-provisional")
            } else if model.busy { HStack { ProgressView(); Text(model.busyNote ?? "Routing…") } }
            if let e = model.error { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.stop.color).font(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true) }
            if !model.navigating && model.route == nil && model.error != nil && model.destination != nil {
                Button { Task { await model.compute() } } label: { Label("Try again", systemImage: "arrow.clockwise") }
                    .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("route-retry")
            }
            if model.isPreparing { PreparingMap(model: model) }
            else if model.route == nil && !model.busy && model.error == nil { Text(hint).font(.subheadline).foregroundStyle(.secondary) }
            if let t = model.timing, ProcessInfo.processInfo.arguments.contains("-fps") { Text(t).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PanelSurface(sheet: model.navigating))
        .modifier(WeatherAheadRefresh(model: model))  // the route before setting off has its own (`RouteSheet`)
        .sheet(isPresented: $alongOpen) { AlongRouteSheet(model: model, first: UserDefaults.standard.string(forKey: "alongSheet")) }
        .background(GeometryReader { g in Color.clear.onAppear { model.panelHeightChanged(g.size.height) }.onChange(of: g.size.height) { _, h in model.panelHeightChanged(h) } })  // NAV-22: the map fits the route above the panel
    }

    /// No route yet (working, waiting for the map, or failed): what was asked for, and the way back.
    private var pendingHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(model.destinationName.map { "To \($0)" } ?? "Directions").font(Theme.Text.heading).lineLimit(1)
            Spacer(minLength: 4)
            Button { model.reset() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
                .foregroundStyle(.secondary).accessibilityLabel("Cancel directions").accessibilityIdentifier("route-cancel")
        }
    }

    /// The roads ahead are not all on the phone and will not be without a change (short of signal or Wi-Fi). Progress
    /// and "all loaded" say nothing the driver has to act on.
    private var roadsProblem: String? {
        switch CorridorPrefetcher.shared.state {
        case .partly, .waitingForWiFi, .noSignal: CorridorPrefetcher.shared.message
        case .idle, .loading, .ready: nil
        }
    }

    /// While navigating: a round button for the same sheet (add a gas or coffee stop without leaving the drive).
    private var alongButton: some View {
        Button { alongOpen = true } label: {
            StopButtonLabel(symbol: "plus", words: "Stop").foregroundStyle(.primary)
                .frame(width: Theme.Size.driveButton, height: Theme.Size.driveButton)
                .background(Theme.panelInset.color, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain).accessibilityLabel("Stops along the route").accessibilityIdentifier("along-route-button")
    }

    /// While navigating: the arrival time large, time and distance left under it, the fuel button and End.
    @ViewBuilder private var guidance: some View {
        HStack(alignment: .center, spacing: Theme.Size.controlGap) {
            if let p = model.progress, let arrival = model.arrival {
                VStack(alignment: .leading, spacing: 0) {
                    let time = arrival.formatted(date: .omitted, time: .shortened)
                    let cut = time.lastIndex { $0.isWhitespace } ?? time.endIndex  // "9:44 AM": the suffix smaller; a 24-hour clock has none
                    (Text((model.stretch == nil ? "" : "About ") + time[..<cut]).font(Theme.Text.timeLeft)
                        + Text(String(time[cut...])).font(Theme.Text.instruction.weight(.bold)))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    TimelineView(.periodic(from: .now, by: 10)) { c in  // ticks between fixes too (LB-053: at least every 30 s)
                        Text("\(Self.duration(max(arrival.timeIntervalSince(c.date), 0))) · \(Self.distance(p.remaining_m + (model.stretch?.rest_m ?? 0)))")
                            .font(.system(size: 17, weight: .medium).monospacedDigit()).foregroundStyle(Theme.inkSoft.color).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            Spacer(minLength: 0)
            alongButton
            Button { model.stopNavigation() } label: { Label("End", systemImage: "stop.fill").labelStyle(.titleAndIcon) }
                .buttonStyle(EndButtonStyle())
        }
        .padding(.horizontal, 6)
    }

    private var hint: String {
        if WorldCoverage.shared.viewOutside { return OutsideCoverage.hint }  // WW-19
        switch model.engineState {
        case .loading, .preparing: return "Preparing map…"
        case .missing where CellDirections.enabled: return "Search for a place, or long-press the map to set a start and a destination."
        case .missing: return "No road graph: copy north-carolina.graph into Documents (app/scripts/sim_data.sh)."
        case .failed(let m): return "Road graph failed to load: \(m)"
        case .ready:
            let from = model.start != nil ? "Long-press again to set the destination." :
                "Long-press to set a start, again for the destination, or search (start: \(model.here == nil ? "none yet" : "your location"))."
            return from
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

/// "+ Stop": the same words and sign before the drive and during it.
struct StopButtonLabel: View {
    var symbol: String
    var words: String
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: symbol).font(.title3.bold())
            Text(words).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// End on the guidance bar: pale red with red ink, as tall as the other driving actions.
private struct EndButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Text.cue).lineLimit(1).fixedSize()
            .foregroundStyle(Theme.endInk.color)
            .padding(.horizontal, 20).frame(minHeight: Theme.Size.driveButton)
            .background(Theme.endFill.color.opacity(configuration.isPressed ? 0.7 : 1), in: .capsule)
    }
}

/// The vehicle limits the route only just fits under and all of the route's warnings, above Start driving.
struct TripWarnings: View {
    var model: RouteModel
    var route: Route
    static let codes: Set<String> = ["toll_not_avoided", "highway_not_avoided", "ferry_not_avoided", "traffic_closure", "destination_only",
                                     "conditional_window", "conditional_assumed", "unverified_limits", "roads_left_out"]
    var body: some View {
        let imperial = RoadWarningSettings.imperial(model.country)
        let tight = model.roadWarningList.filter { $0.kind.isLimit && $0.emphasis == .tight }
            .map { w in "Tight fit: " + RoadWarningText.title(w, imperial: imperial) + (RoadWarningText.spare(w, imperial: imperial).map { ", \($0) to spare" } ?? "") }
        // every warning of the route before Start: the ones that change the trip first
        let lines = tight + (route.warnings.filter { Self.codes.contains($0.code) } + route.warnings.filter { !Self.codes.contains($0.code) }).map(\.message)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, t in  // every one in full: nothing behind "more"
                    Label { Text(t).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .font(Theme.Text.secondary.weight(.semibold))
                }
            }
            .foregroundStyle(Theme.lookInk.color)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.lookFill.color, in: .rect(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trip-warnings")
        }
    }
}

/// As tall as its content up to `maxHeight`, scrolling beyond that.
struct CappedScroll<Content: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content.frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, maxHeight))
    }
}

struct TurnRow: View {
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

/// The route's own screen and the bar of a drive are bottom sheets like Home; the other panels stay floating cards.
private struct PanelSurface: ViewModifier {
    var sheet: Bool
    func body(content: Content) -> some View {
        if sheet { content.sheetSurface() } else { content.drivePanel() }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
