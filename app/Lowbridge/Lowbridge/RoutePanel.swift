import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgeRegions
import SwiftUI

/// Bottom panel while there is no route yet (engine state, errors), and the bar of a drive. A route before you set off is `RouteSheet`.
struct RoutePanel: View {
    var model: RouteModel
    @State private var alongOpen = false  // NAV-25: the "Along your route" sheet
    @State private var offersOpen = false  // the drive bar pulled up
    @State private var offers = DriveOffers()
    @State private var stopped = false  // standing still, until under way again
    @Environment(\.dynamicTypeSize) private var typeSize

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.navigating && !model.arrivalSession.latched { grabber }
            if !model.navigating && model.route == nil && (model.destination != nil || model.busy || model.error != nil) { pendingHeader }
            if model.navigating { if model.arrivalSession.latched { ArrivalPanel(model: model) } }
            else if model.route == nil { VehicleChip(model: model) }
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
            // The bar is last, at the bottom edge: whatever is said above it, Stop and End stay where the thumb left them.
            if model.navigating && !model.arrivalSession.latched {
                if offersOpen { driveMore }
                if !model.stopActions.isEmpty { stopActionRow }
                guidance
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PanelSurface(sheet: model.navigating))
    }

    var body: some View {
        events(panel)
        .modifier(WeatherAheadRefresh(model: model))  // the route before setting off has its own (`RouteSheet`)
        .sheet(isPresented: $alongOpen) { AlongRouteSheet(model: model, first: UserDefaults.standard.string(forKey: "alongSheet")) }
        .background(GeometryReader { g in Color.clear.onAppear { model.panelHeightChanged(g.size.height) }.onChange(of: g.size.height) { _, h in model.panelHeightChanged(h) } })  // NAV-22: the map fits the route above the panel
    }

    /// What opens, closes and runs out on the drive bar. Apart from `body` so that the compiler can type it.
    private func events(_ view: some View) -> some View {
        view
        // Pulled up, the panel grows from its top: the bar, at the bottom, does not move.
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { g in
            guard model.navigating, !model.arrivalSession.latched, abs(g.translation.height) > abs(g.translation.width) else { return }
            setOffers(g.translation.height < 0)
        })
        .onChange(of: model.navigating) { _, on in if !on { setOffers(false) } }
        .onChange(of: model.arrivalSession.latched) { _, latched in if latched { setOffers(false) } }
        .onChange(of: model.standingStill, initial: true) { _, still in if still { stopped = true } }
        .onChange(of: model.underWay) { _, moving in if moving { stopped = false } }
        // priced again every half minute, and after a new route; not while a reroute is being worked out, which it would delay
        .task(id: offersOpen && !model.rerouting && !model.lostRoute ? model.routeID : -1) {
            guard offersOpen else { return }
            guard !model.rerouting, !model.lostRoute else { offers.pause(); return }
            while !Task.isCancelled {
                offers.load(model: model)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: model.reachedUncommitted) { _, _ in model.expireStopActions() }
        .task(id: model.stopActions) {  // the next button to run out
            guard let t = model.stopActions.nextExpiry else { return }
            try? await Task.sleep(for: .seconds(max(t.timeIntervalSinceNow, 0) + 0.05))
            if !Task.isCancelled { model.expireStopActions() }
        }
    }

    /// No route yet (working, waiting for the map, or failed): what was asked for, and the way back.
    private var pendingHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(model.destinationName.map { "To \($0)" } ?? "Directions").font(Theme.Text.heading).lineLimit(2).fixedSize(horizontal: false, vertical: true)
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

    /// While navigating: Stop, the time left large with the distance and arrival time under it, and End.
    private var guidance: some View {
        HStack(alignment: .center, spacing: Theme.Size.controlGap) {
            alongButton
            VStack(spacing: 0) {
                if model.rerouting || model.lostRoute {
                    VStack(spacing: 0) {
                        Text("Updating").font(Theme.Text.timeLeft).lineLimit(1).minimumScaleFactor(0.6)
                        Text("arrival time").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.inkSoft.color).lineLimit(1)
                    }
                } else if let p = model.progress, let arrival = model.arrival {
                    TimelineView(.periodic(from: .now, by: 10)) { c in  // ticks between fixes too (LB-053: at least every 30 s)
                        let estimated = model.approximatePosition != nil  // no GPS: worked out from the last known speed
                        let about = estimated ? "~" : model.stretch == nil ? "" : "About "
                        VStack(spacing: 0) {
                            Text(about + Self.duration(max(arrival.timeIntervalSince(c.date), 0)))
                                .font(Theme.Text.timeLeft).lineLimit(1).minimumScaleFactor(0.6)
                            Text(estimated ? "last estimate" : "\(Self.distance(p.remaining_m + (model.stretch?.rest_m ?? 0))) · \(arrival.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 17, weight: .medium).monospacedDigit()).foregroundStyle(Theme.inkSoft.color)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine).accessibilityIdentifier("drive-time")
            Button { model.stopNavigation() } label: { Label("End", systemImage: "stop.fill").labelStyle(.titleAndIcon) }
                .buttonStyle(EndButtonStyle())
        }
        .padding(.horizontal, 6)
    }

    private var grabber: some View {
        Button { setOffers(!offersOpen) } label: {
            Capsule().fill(Theme.inkSoft.color.opacity(0.4)).frame(width: 40, height: 5)
                .frame(maxWidth: .infinity, minHeight: 16).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(offersOpen ? "Close stops ahead" : "Stops ahead").accessibilityIdentifier("drive-grabber")
    }

    private func setOffers(_ open: Bool) {
        offersOpen = open
        if !open { offers.close() }
    }

    /// The bar pulled up: the stops ahead with what each adds. Standing still also the whole search and sharing the arrival
    /// time. Moving, with warnings stacked over the road or at the accessibility text sizes, one stop only.
    private var driveMore: some View {
        let big = typeSize.isAccessibilitySize  // no icon then, and the minutes go under the name
        let crowded = !stopped && (big || (model.roadWarnings?.others.count ?? 0) >= 2)  // two large rows hid the car
        let done = model.traveled_m
        return VStack(alignment: .leading, spacing: 6) {
            if offers.looking {
                HStack(spacing: 10) { ProgressView(); Text("Looking along your route…").foregroundStyle(Theme.inkSoft.color) }
                    .frame(minHeight: Theme.Size.driveButton)
            } else if offers.rows.isEmpty {
                Text("No gas or coffee close to the route here.").font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color)
                    .frame(minHeight: Theme.Size.driveButton)
            }
            ForEach(Array(offers.rows.prefix(crowded ? 1 : 2).enumerated()), id: \.offset) { i, r in
                Button { model.addAlongStop(r); setOffers(false) } label: {
                    HStack(spacing: 10) {
                        if !big { Image(systemName: AlongSheetModel.icon(forCategory: r.stop.category)).font(.headline).frame(width: 26) }
                        let ahead = "\(Self.distance(max(r.absoluteAlongM - done, 0))) ahead"
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.title).font(.headline).lineLimit(big ? 2 : 1).multilineTextAlignment(.leading)
                            Text(big ? "\(r.minutesText) · \(ahead)" : "\(ahead) · \(r.sideText)")
                                .font(.footnote).foregroundStyle(Theme.inkSoft.color).lineLimit(big ? 2 : 1).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 4)
                        if !big { Text(r.minutesText).font(Theme.Text.cue).monospacedDigit() }
                        Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(Theme.go.color)
                    }
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton)
                    .background(Theme.panelInset.color, in: .rect(cornerRadius: 14))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityIdentifier("drive-offer-\(i)")
                .accessibilityHint("Adds this stop")
            }
            if stopped {
                Button { setOffers(false); alongOpen = true } label: {
                    Label("Search along the route", systemImage: "magnifyingglass").font(Theme.Text.secondary.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTap, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.go.color).accessibilityIdentifier("drive-search")
                ShareArrivalButton(model: model) {
                    Label("Share arrival time", systemImage: "square.and.arrow.up").font(Theme.Text.secondary.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTap, alignment: .leading).contentShape(.rect)
                }
                .foregroundStyle(Theme.go.color)
            }
        }
        .padding(.horizontal, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)  // larger than this and two stops would take the road
    }

    /// Remove and Retry for a stop, each in its own half. An empty half stays empty, so neither button moves while it can
    /// be pressed (`StopActions`).
    private var stopActionRow: some View {
        HStack(spacing: Theme.Size.controlGap) {
            ForEach(0..<2, id: \.self) { i in
                if let a = model.stopActions.places[i] {
                    let remove = a.kind == .remove
                    Button { model.press(a) } label: {
                        Label("\(remove ? "Remove" : "Retry") \(a.name)", systemImage: remove ? "arrow.uturn.backward" : "arrow.clockwise")
                            .font(Theme.Text.secondary.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.minTap)
                            .background(Theme.panelInset.color, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(remove ? "stop-remove" : "stop-retry")
                } else {
                    Color.clear.frame(maxWidth: .infinity).frame(height: Theme.Size.minTap)
                }
            }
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
        .dynamicTypeSize(...DynamicTypeSize.xLarge)  // inside a round button: it must not spill out
        .accessibilityShowsLargeContentViewer { Label(words, systemImage: symbol) }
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
