import LowbridgeEngine
import LowbridgeGuidance
import LowbridgeRegions
import SwiftUI

/// Bottom panel: engine state, errors, route summary and the turn list (tap a turn to zoom to it).
struct RoutePanel: View {
    var model: RouteModel
    var screenHeight: CGFloat = 844  // caps the middle of the route sheet, so its close button stays on screen
    @State private var expanded = false  // the turn list; the lane moments (when there are any) come first
    @State private var alongOpen = false  // NAV-25: the "Along your route" sheet
    @State private var details = false    // tolls, costs, what is on the route and the turns: one tap below the first view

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
            if let r = model.route, !model.navigating {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let n = model.destinationName { Text("To \(n)").font(Theme.Text.routeTitle).lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true) }
                        let more = model.stretch  // the rest of a long trip is an estimate until it is planned
                        let s = r.duration_s + (more?.rest_s ?? 0)
                        let time = Text((more == nil ? "" : "About ") + Self.duration(s)).font(Theme.Text.sheetTitle).foregroundStyle(Theme.go.color)
                        let at = model.departureDate.addingTimeInterval(s)
                        // a trip of most of a day or more also says which day it ends
                        let when = s < 20 * 3600 ? at.formatted(date: .omitted, time: .shortened) : at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
                        let rest = Text("\(Self.distance(r.distance_m + (more?.rest_m ?? 0))) · arrive \(more == nil ? "" : "about ")\(when)")
                            .font(Theme.Text.secondary).foregroundStyle(.secondary)
                        if model.routes.count > 1, !model.searching, more == nil {  // the chosen route's card below has its time
                            rest.lineLimit(1).minimumScaleFactor(0.8)
                        } else {
                            ViewThatFits(in: .horizontal) {  // a long trip ("40 h 14 min") puts the distance under the time
                                HStack(alignment: .firstTextBaseline, spacing: 10) { time.lineLimit(1).fixedSize(); rest.lineLimit(1).fixedSize() }
                                VStack(alignment: .leading, spacing: 0) { time.lineLimit(1).minimumScaleFactor(0.7); rest.lineLimit(1).minimumScaleFactor(0.8) }
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    if !model.underWay {  // choosing who gets it is not for a moving car
                        ShareArrivalButton(model: model) {
                            Image(systemName: "square.and.arrow.up").font(.headline).frame(width: 37, height: 37).background(Theme.panelInset.color, in: .circle).minTap()
                        }
                        .foregroundStyle(.secondary)
                    }
                    Button { model.reset() } label: {
                        Image(systemName: "xmark").font(.headline).frame(width: 37, height: 37).background(Theme.panelInset.color, in: .circle).minTap()
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear route")
                }
                CappedScroll(maxHeight: max(100, screenHeight - 440 - (details ? 200 : 0))) { VStack(alignment: .leading, spacing: 8) {
                if let c = model.destinationCredit { Text(c).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }  // LB-084
                if let t = r.traffic { TrafficCredit(delay_s: t.delay_s) }  // LB-199: TomTom attribution whenever live traffic was used
                if !model.searching && model.stretch == nil { RouteChoiceBlock(model: model) }  // NAV-22: depart/arrive, cards, tags, why
                TripWarnings(model: model, route: r)  // what changes the trip is read before Start, not behind Trip details
                if !model.searching { WeatherAheadLines(model: model) }  // weather and low sun, timed to the drive
                if !model.searching { ParkingRow(model: model) }  // where to leave the car, before setting off
                if !model.searching, let h = HardMoment.first(route: r) { HardMomentRow(moment: h) }
                if model.voice.settings.level.coaches {
                    Label("Guided drive: I'll say what to look for at each turn.", systemImage: "graduationcap.fill")
                        .font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(Theme.act.color).fixedSize(horizontal: false, vertical: true)
                }
                if model.stretch != nil { Text("You can set off now: the first \(Self.distance(r.distance_m)) are ready.").font(Theme.Text.secondary).accessibilityIdentifier("first-stretch") }
                } }
                HStack(spacing: 10) {
                    Button { model.startNavigation() } label: { Label("Start driving", systemImage: "location.north.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(DriveButtonStyle(wide: true, radius: 18)).accessibilityIdentifier("start-driving")
                    Button { if model.addingStop { model.addingStop = false } else { alongOpen = true } } label: {
                        StopButtonLabel(symbol: model.addingStop ? "xmark" : "plus", words: model.addingStop ? "Cancel" : "Stop")
                            .foregroundStyle(Theme.go.color)
                            .frame(width: Theme.Size.driveButton, height: Theme.Size.driveButton)
                            .background(Theme.go.color.opacity(0.1), in: .rect(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.addingStop ? "Cancel adding a stop" : "Add stop").accessibilityIdentifier("add-stop")
                }
                if model.addingStop { Text("Search or long-press the map for a stop.").font(Theme.Text.secondary) }
                Button { withAnimation(.snappy) { details.toggle() } } label: {
                    Label(details ? "Hide trip details" : "Trip details: tolls, fuel, turns", systemImage: details ? "chevron.down" : "chevron.up")
                        .font(Theme.Text.tile).foregroundStyle(Theme.go.color).frame(maxWidth: .infinity, minHeight: Theme.Size.minTap)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityIdentifier("route-details-toggle")
                if details && !model.searching {  // NAV-22: the details scroll in a short window, so the map keeps the route in view while choosing
                    ScrollView { VStack(alignment: .leading, spacing: 8) {
                        if model.stretch == nil { TollCostCard(model: model, route: r) }  // NAV-12
                        CoachBriefing(model: model)  // ND-4: Beginner: what is on the route, with the rule cards
                        stopList(r)
                        if model.stretch == nil { SaveTripRow(model: model) }  // NAV-5
                        RouteWarningSummary(model: model)  // LB-041: signs, crossings and vehicle limits on this route
                        sheetList(r)
                        VehicleChip(model: model)
                    } }.frame(height: 200).accessibilityIdentifier("route-details")
                }
            }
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
        .modifier(PanelSurface(sheet: model.route != nil || model.navigating))
        .modifier(WeatherAheadRefresh(model: model))
        .sheet(isPresented: $alongOpen) { AlongRouteSheet(model: model, first: UserDefaults.standard.string(forKey: "alongSheet")) }
        .onChange(of: model.route != nil) { _, has in if has, UserDefaults.standard.string(forKey: "alongSheet") != nil { alongOpen = true } }  // -alongSheet gas|coffee|...: screenshots and tests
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

    /// Stops in driving order (LB-051) and the deadline, summed up in one row that opens the trip sheet (NAV-25); add a stop.
    @ViewBuilder private func stopList(_ r: Route) -> some View {
        if !model.stops.isEmpty || { if case .arriveBy = model.tripTime { return true }; return false }() {
            TripStopsSummary(model: model)  // NAV-25 (US-33): the stops, times and deadline open as a sheet with drag to reorder
        }
        if !model.addingStop {
            Button { alongOpen = true } label: { Label("Stops along the route", systemImage: "fuelpump").font(.subheadline).frame(minHeight: Theme.Size.minTap) }
                .accessibilityIdentifier("along-route-button")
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
private struct StopButtonLabel: View {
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
private struct CappedScroll<Content: View>: View {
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
