import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// What Directions was pressed on, so Back from the route returns there with the same results and the same place open.
@MainActor @Observable
final class RouteOrigin {
    static let shared = RouteOrigin()
    private(set) var place: PickedPlace?
    private(set) var results: PlaceResults.Snapshot?
    var exists: Bool { place != nil || results != nil }

    func remember(place: PickedPlace?, results: PlaceResults.Snapshot?) { self.place = place; self.results = results }
    func clear() { place = nil; results = nil }
}

/// A route before you set off (interface-next): the time large, the other ways, then Start where the thumb is with every
/// warning of the trip directly above it. Pulled up, tolls, stops, the roads and the turns.
struct RouteSheet: View {
    var model: RouteModel
    var route: Route
    @Binding var detent: SheetDetent
    var room: CGFloat
    /// Nil when the route was not opened from a place or a result.
    var back: (() -> Void)?
    @State private var alongOpen = false  // NAV-25: the "Along your route" sheet
    @State private var expanded = false   // the turn list
    @State private var opened = false     // the details are built the first time the sheet goes all the way up

    var body: some View {
        BottomSheet(detent: $detent, room: room, page: "route", onRest: { model.panelHeightChanged($0) }) {  // NAV-22: the map fits the route above
            head
        } peek: {
            choices
        } rest: {
            details
        } foot: {
            start
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("route-sheet")
        .modifier(WeatherAheadRefresh(model: model))
        .sheet(isPresented: $alongOpen) { AlongRouteSheet(model: model, first: UserDefaults.standard.string(forKey: "alongSheet")) }
        .onAppear { if UserDefaults.standard.string(forKey: "alongSheet") != nil { alongOpen = true } }  // -alongSheet gas|coffee|...: screenshots and tests
        .onChange(of: detent) { _, d in if d == .full { opened = true } }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 4) {
                if let back {
                    Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 18, weight: .bold)).minTap() }
                        .buttonStyle(.plain).accessibilityLabel("Back").accessibilityIdentifier("route-back")
                }
                if let n = model.destinationName {
                    ViewThatFits(in: .horizontal) {
                        Text("To \(n)").font(Theme.Text.routeTitle).lineLimit(1).fixedSize()
                        Text("To \(n)").font(.system(size: 20, weight: .bold)).lineLimit(1).fixedSize()
                        Text("To \(n)").font(Theme.Text.routeTitle).lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                    }
                    .layoutPriority(1)  // before the spacer: the name gets the room there is
                    .padding(.top, 10)
                }
                Spacer(minLength: 4)
                if !model.underWay {  // choosing who gets it is not for a moving car
                    ShareArrivalButton(model: model) { round("square.and.arrow.up") }.foregroundStyle(.secondary)
                }
                Button { model.reset() } label: { round("xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear route")
            }
            time
            if let c = model.destinationCredit { Text(c).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }  // LB-084
            if let t = route.traffic { TrafficCredit(delay_s: t.delay_s) }  // LB-199: TomTom attribution whenever live traffic was used
            if model.stretch != nil { Text("You can set off now: the first \(RoutePanel.distance(route.distance_m)) are ready.").font(Theme.Text.secondary).accessibilityIdentifier("first-stretch") }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func round(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.headline).frame(width: 37, height: 37).background(Theme.panelInset.color, in: .circle).minTap()
    }

    /// "23 min · 8.4 mi · arrive 9:41". The rest of a long trip is an estimate until it is planned.
    private var time: some View {
        let more = model.stretch
        let s = route.duration_s + (more?.rest_s ?? 0)
        let at = model.departureDate.addingTimeInterval(s)
        // a trip of most of a day or more also says which day it ends
        let when = s < 20 * 3600 ? at.formatted(date: .omitted, time: .shortened) : at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        let big = Text((more == nil ? "" : "About ") + RoutePanel.duration(s)).font(Theme.Text.sheetTitle).foregroundStyle(Theme.eta.color)
        let rest = Text("\(RoutePanel.distance(route.distance_m + (more?.rest_m ?? 0))) · arrive \(more == nil ? "" : "about ")\(when)")
            .font(Theme.Text.secondary).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {  // a long trip ("40 h 14 min") puts the distance under the time
            HStack(alignment: .firstTextBaseline, spacing: 10) { big.lineLimit(1).fixedSize(); rest.lineLimit(1).fixedSize() }
            VStack(alignment: .leading, spacing: 0) { big.lineLimit(1).minimumScaleFactor(0.7); rest.lineLimit(1).minimumScaleFactor(0.8) }
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.searching && model.stretch == nil { RouteChoiceBlock(model: model) }  // NAV-22: depart/arrive, cards, tags, why
            if !model.searching { WeatherAheadLines(model: model) }  // weather and low sun, timed to the drive
            if !model.searching, let h = HardMoment.first(route: route) { HardMomentRow(moment: h) }
            if !model.searching { ParkingRow(model: model) }  // where to leave the car, before setting off
            Button { detent = detent == .full ? .mid : .full } label: {
                Label(detent == .full ? "Hide trip details" : "Trip details: tolls, fuel, turns", systemImage: detent == .full ? "chevron.down" : "chevron.up")
                    .font(Theme.Text.tile).foregroundStyle(Theme.go.color).frame(maxWidth: .infinity, minHeight: Theme.Size.minTap)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityIdentifier("route-details-toggle")
        }
        .padding(.horizontal, 16).padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.voice.settings.level.coaches {
                Label("Guided drive: I'll say what to look for at each turn.", systemImage: "graduationcap.fill")
                    .font(Theme.Text.secondary.weight(.semibold)).foregroundStyle(Theme.act.color).fixedSize(horizontal: false, vertical: true)
            }
            if opened && !model.searching {
                if model.stretch == nil { TollCostCard(model: model, route: route) }  // NAV-12
                CoachBriefing(model: model)  // ND-4: Beginner: what is on the route, with the rule cards
                stopList
                if model.stretch == nil { SaveTripRow(model: model) }  // NAV-5
                RouteWarningSummary(model: model)  // LB-041: signs, crossings and vehicle limits on this route
                sheetList
                VehicleChip(model: model)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("route-details")
    }

    /// Always on screen: what changes the trip, then Start.
    private var start: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.busy { HStack { ProgressView(); Text(model.busyNote ?? "Routing…") } }
            if let e = model.error { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.stop.color).font(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true) }
            CappedScroll(maxHeight: 132) { TripWarnings(model: model, route: route) }  // every one in full, scrolling when there are many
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
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Stops in driving order (LB-051) and the deadline, summed up in one row that opens the trip sheet (NAV-25); add a stop.
    @ViewBuilder private var stopList: some View {
        if !model.stops.isEmpty || { if case .arriveBy = model.tripTime { return true }; return false }() {
            TripStopsSummary(model: model)  // NAV-25 (US-33): the stops, times and deadline open as a sheet with drag to reorder
        }
        if !model.addingStop {
            Button { alongOpen = true } label: { Label("Stops along the route", systemImage: "fuelpump").font(.subheadline).frame(minHeight: Theme.Size.minTap) }
                .accessibilityIdentifier("along-route-button")
        }
    }

    /// The lane moments and, folded away by default, the turn list.
    private var sheetList: some View {
        VStack(alignment: .leading, spacing: 8) {
            LaneMomentList(model: model)
            DisclosureGroup("Turn by turn", isExpanded: $expanded) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(route.maneuvers.enumerated()), id: \.offset) { _, m in
                        Button { model.focus(m) } label: { TurnRow(m: m) }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .font(.subheadline.weight(.semibold)).tint(.secondary)
        }
    }
}
