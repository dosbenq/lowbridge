import CoreLocation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeSearch
import Observation
import SwiftUI

/// NAV-25 (US-32, LB-077): the "Along your route" sheet. On a freeway it opens on the exits ahead: what is at each, and how far
/// (docs/interfaces/exit_stops.md). Chips (Gas, Coffee, Food, EV, ..., then the brands found), places ranked by the
/// minutes they add, which side of the road, and one big Add that puts the stop in driving order and routes again. The ranking is
/// LB-063 (`PlaceSearch.alongStops`); what the sheet shows and where a stop goes are tested in `app/AlongRoute`.
@MainActor @Observable final class AlongSheetState {
    var selected: AlongChip?
    var brands: [AlongChip] = []
    var phase = AlongSheetModel.Phase.loading { didSet { AlongSheetStatus.shared.text = Self.describe(phase, selected) } }
    var windowNote: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var token: CancelToken?
    @ObservationIgnored private var generation = 0

    private static func describe(_ p: AlongSheetModel.Phase, _ c: AlongChip?) -> String {
        let chip = c?.id.replacingOccurrences(of: " ", with: "_") ?? "none"
        switch p {
        case .loading: return "\(chip):loading"
        case .rows(let r): return "\(chip):rows=\(r.count)"
        case .exits(let e): return "\(chip):rows=\(e.count)"
        case .nothing: return "\(chip):nothing"
        case .failed: return "\(chip):failed"
        }
    }

    /// Where the list of exits on screen was looked up from, in metres of the route.
    @ObservationIgnored private(set) var exitsFromM = 0.0

    /// `quietly`: look again behind the list on screen (the car has moved on), with no spinner and no error in its place.
    func select(_ chip: AlongChip, model: RouteModel, quietly: Bool = false) {
        task?.cancel(); token?.cancel()
        generation += 1
        let mine = generation, tok = CancelToken()
        token = tok; selected = chip
        if !quietly { phase = .loading }
        guard let a = model.alongRoute, let e = model.engine else { phase = .failed("No route to search along."); return }
        if chip.id == AlongSheetModel.exitsChip.id { return lookAtExits(.init(route: a.route, request: a.request, from_m: a.from_m, engine: e), mine: mine, quietly: quietly) }
        let along = PlaceSearch.Along(route: a.route, request: a.request, from_m: a.from_m, engine: e)
        let line = a.route.geometry.coordinates
        let windowed = a.route.distance_m - a.from_m > PlaceSearch.alongWindowM
        task = Task { [weak self] in
            let t0 = CACurrentMediaTime()
            let out = await PlaceSearch.shared.alongStops(along, chip.query, n: 8, cancel: tok)
            guard let self, mine == self.generation, !Task.isCancelled else { return }
            let ms = (CACurrentMediaTime() - t0) * 1000
            switch out {
            case .failed(let m): phase = .failed(m)
            case .noData: phase = .failed("There is no search data for the road ahead yet. Check your connection.")
            case .stops(let stops, let shards, let search):
                if !chip.isBrand { brands = AlongSheetModel.brandChips(in: stops) }
                windowNote = windowed ? "Showing the next 150 mi of your route." : nil
                phase = stops.isEmpty ? .nothing(AlongSheetModel.nothingText(query: chip.query))
                                      : .rows(AlongSheetModel.rows(stops, route: line, rangeStartM: a.from_m))
                NSLog("ALONG_SHEET chip=%@ rows=%d total_ms=%.0f shards_ms=%.0f search_ms=%.0f", chip.id, stops.count, ms, shards, search)
            }
        }
    }

    private func lookAtExits(_ along: PlaceSearch.Along, mine: Int, quietly: Bool) {
        windowNote = nil
        exitsFromM = along.from_m
        let tok = token ?? CancelToken()
        task = Task { [weak self] in
            let t0 = CACurrentMediaTime()
            let out = await PlaceSearch.shared.exitStops(along, cancel: tok)
            guard let self, mine == self.generation, !Task.isCancelled else { return }
            let nothing = AlongSheetModel.Phase.nothing("No gas, food or rest area found at the exits in the next 30 miles")
            switch out {
            case .failed(let m): if !quietly { phase = .failed(m) }
            case .noData: if !quietly { phase = .failed("There is no search data for the road ahead yet. Check your connection.") }
            case .exits(let exits):
                phase = exits.isEmpty ? nothing : .exits(exits)
                NSLog("EXIT_STOPS exits=%d total_ms=%.0f", exits.count, (CACurrentMediaTime() - t0) * 1000)
            }
        }
    }

    func close() { task?.cancel(); token?.cancel(); generation += 1; AlongSheetStatus.shared.text = "closed" }
}

/// The drive bar pulled up (interface-next): the gas and the coffee stop ahead that add the least time, one tap each. Looked
/// up again from where the car is whenever it is shown; nothing is kept from an earlier point of the trip.
@MainActor @Observable final class DriveOffers {
    var rows: [AlongRow] = []
    var looking = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var token: CancelToken?

    func load(model: RouteModel) {
        task?.cancel(); token?.cancel()
        guard let a = model.alongRoute, let e = model.engine else { rows = []; looking = false; return }
        let tok = CancelToken()
        token = tok; looking = rows.isEmpty
        let along = PlaceSearch.Along(route: a.route, request: a.request, from_m: a.from_m, engine: e)
        let line = a.route.geometry.coordinates
        task = Task { [weak self] in
            var found: [AlongRow] = []
            for chip in AlongSheetModel.categoryChips.prefix(2) {
                let out = await PlaceSearch.shared.alongStops(along, chip.query, n: 4, cancel: tok)
                if Task.isCancelled { return }
                guard case .stops(let stops, _, _) = out else { continue }
                let best = AlongSheetModel.rows(stops, route: line, rangeStartM: a.from_m).first { r in
                    r.absoluteAlongM - a.from_m > 150  // not one that is being passed
                        && !model.stops.contains { abs($0.coord.latitude - r.stop.lat) < 1e-4 && abs($0.coord.longitude - r.stop.lon) < 1e-4 }
                }
                if let best { found.append(best) }
            }
            self?.rows = found; self?.looking = false
        }
    }

    /// Gives up the pricing under way and keeps what is already listed.
    func pause() { task?.cancel(); token?.cancel(); looking = rows.isEmpty }

    func close() { task?.cancel(); token?.cancel(); rows = []; looking = false }
}

/// What the UI tests read (`uiStatus`): "closed", or the chip and what the sheet shows.
@MainActor @Observable final class AlongSheetStatus {
    static let shared = AlongSheetStatus()
    var text = "closed"
}

struct AlongRouteSheet: View {
    var model: RouteModel
    @State private var state = AlongSheetState()
    @State private var stopped = false  // standing still, until under way again: a creep in a queue does not take the row away
    @Environment(\.dismiss) private var dismiss
    @State private var hasExits = false
    private let first: String?

    init(model: RouteModel, first: String? = nil) { self.model = model; self.first = first }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Along your route").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(showingExits ? "Exits in the order you reach them" : "Sorted by time added to your trip").font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
                    .foregroundStyle(Theme.inkSoft.color).accessibilityLabel("Close").accessibilityIdentifier("along-close")
            }
            chips
            // Before the drive a stop can be any place: the search field takes it. While driving only the kinds above, no typing.
            if !model.navigating {
                Button { dismiss(); model.addingStop = true } label: {
                    Label("Search for another place", systemImage: "magnifyingglass").font(Theme.Text.secondary.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTap, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.go.color).accessibilityIdentifier("along-search")
            }
            // While driving, sending the arrival time is offered here, standing still only: nothing on the driving screen itself.
            if model.navigating && stopped {
                ShareArrivalButton(model: model) {
                    Label("Share arrival time", systemImage: "square.and.arrow.up").font(Theme.Text.secondary.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTap, alignment: .leading).contentShape(.rect)
                }
                .foregroundStyle(Theme.go.color)
            }
            content
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 14)
        .accessibilityIdentifier("along-sheet")
        .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationBackground(Theme.panel.color)  // solid: the map showing through made the rows hard to read
        .onAppear { if state.selected == nil { open() } }
        .onChange(of: model.standingStill, initial: true) { _, still in if still { stopped = true } }
        .onChange(of: model.underWay) { _, moving in if moving { stopped = false } }
        .onDisappear { state.close() }
        .onChange(of: model.route?.distance_m) { if showingExits { state.select(AlongSheetModel.exitsChip, model: model) } }  // rerouted: other exits
        .onChange(of: Int(max(doneM - state.exitsFromM, 0) / 8000)) { _, n in  // 5 miles on: there are more exits to see
            if n > 0 && showingExits { state.select(AlongSheetModel.exitsChip, model: model, quietly: true) }
        }
    }

    private var showingExits: Bool { state.selected?.id == AlongSheetModel.exitsChip.id }
    private var doneM: Double {
        guard model.navigating, let r = model.route, let p = model.progress else { return 0 }
        return max(r.distance_m - p.remaining_m, 0)
    }

    /// The first chip: the exits when driving on a freeway that has some ahead, else the one asked for, else Gas.
    private func open() {
        var onFreeway = false
        if let a = model.alongRoute, let e = model.engine {
            hasExits = !e.highwayExits(route: a.route, fromM: a.from_m, toM: a.from_m + AlongRoute.exitWindowM).isEmpty
            onFreeway = model.navigating && e.isOnFreeway(route: a.route, atM: a.from_m)
        }
        let asked = first ?? (hasExits && onFreeway ? AlongSheetModel.exitsChip.id : "fuel")
        let chips = (hasExits ? [AlongSheetModel.exitsChip] : []) + AlongSheetModel.categoryChips
        state.select(chips.first { $0.id == asked } ?? AlongSheetModel.categoryChips[0], model: model)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach((hasExits ? [AlongSheetModel.exitsChip] : []) + AlongSheetModel.categoryChips + state.brands) { c in
                    let on = state.selected?.id == c.id
                    Button { state.select(c, model: model) } label: {
                        Text(c.label.replacingOccurrences(of: " charging", with: "")).font(Theme.Text.secondary.weight(.semibold)).padding(.horizontal, 18).frame(minHeight: Theme.Size.minTap)
                            .background(on ? Theme.go.color.opacity(0.2) : Color.secondary.opacity(0.14), in: .capsule)
                            .overlay(Capsule().stroke(on ? Theme.go.color : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("along-chip-\(c.id)").accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch state.phase {
        case .loading:
            HStack(spacing: 10) { ProgressView(); Text("Looking along your route…").foregroundStyle(Theme.inkSoft.color) }
                .padding(.vertical, 24).accessibilityIdentifier("along-loading")
        case .nothing(let t):
            Label(t, systemImage: "magnifyingglass").foregroundStyle(Theme.inkSoft.color).padding(.vertical, 24).accessibilityIdentifier("along-nothing")
        case .failed(let m):
            VStack(alignment: .leading, spacing: 8) {
                Label("Search along the route failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.stop.color).font(Theme.Text.secondary.weight(.semibold))
                Text(m).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color)
                if let c = state.selected { Button("Try again") { state.select(c, model: model) }.buttonStyle(DriveButtonStyle()) }
            }.padding(.vertical, 16).accessibilityIdentifier("along-failed")
        case .exits(let exits):
            exitList(ExitStops.ahead(exits, doneM: doneM))
        case .rows(let rows):
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        row(r, index: i)
                        Divider()
                    }
                    if rows.contains(where: { $0.chargerLine != nil }) { Text(ChargerInfo.caveat).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).padding(.top, 8) }
                    if let n = state.windowNote { Text(n).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).padding(.top, 8) }
                }
            }
        }
    }

    @ViewBuilder private func exitList(_ exits: [ExitStops]) -> some View {
        if exits.isEmpty {
            Label("Looking further ahead…", systemImage: "magnifyingglass").foregroundStyle(Theme.inkSoft.color).padding(.vertical, 24)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(exits.enumerated()), id: \.element.id) { i, x in exitBlock(x, index: i) }
                }
                .padding(.bottom, 12)
            }
        }
    }

    /// "Exit 279 · 4 min", what the sign says, and one button per stop: a tap adds it.
    private func exitBlock(_ x: ExitStops, index i: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(x.title).font(Theme.Text.cue).padding(.horizontal, 10).padding(.vertical, 3)
                    .foregroundStyle(Theme.signText.color).background(Theme.signGreen.color, in: .rect(cornerRadius: 8))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Text(timeTo(x.exit.along_m)).font(Theme.Text.cue).monospacedDigit()
            }
            let away = RoutePanel.distance(max(x.exit.along_m - doneM, 0))
            Text(x.exit.sign.isEmpty ? away : "\(x.exit.sign) · \(away)")
                .font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color).lineLimit(2)
            ForEach(x.places) { p in
                Button { model.addAlongStop(p.row); dismiss() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: p.kind.icon).font(.headline).frame(width: 26)
                        Text(p.name).font(.headline).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(p.row.minutesText).font(Theme.Text.secondary).monospacedDigit().foregroundStyle(Theme.inkSoft.color)
                        Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(Theme.go.color)
                    }
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton)
                    .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 14))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityIdentifier("exit-add-\(i)-\(p.kind.rawValue)")
                .accessibilityLabel("Add \(p.accessibilityText)")
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("exit-\(i)")
    }

    /// Driving time from the car to a point of the route, at the pace the arrival time now assumes.
    private func timeTo(_ alongM: Double) -> String {
        guard let r = model.route else { return "" }
        var s = ExitTiming.seconds(r.maneuvers.map { (distance_m: $0.distance_m, duration_s: $0.duration_s) }, fromM: doneM, toM: alongM)
        if model.navigating, let p = model.progress, p.remaining_s > 60, let arrival = model.arrival {
            s *= min(max(arrival.timeIntervalSinceNow / p.remaining_s, 0.8), 1.8)  // traffic and how this driver drives
        }
        return ExitTiming.text(seconds: s)
    }

    private func row(_ r: AlongRow, index i: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title).font(.headline).lineLimit(2)
                Text(r.subtitle.replacingOccurrences(of: " mi ahead", with: "\u{00A0}mi\u{00A0}ahead").replacingOccurrences(of: " ft ahead", with: "\u{00A0}ft\u{00A0}ahead"))  // the distance stays in one piece
                    .font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color).lineLimit(2)
                if let c = r.chargerLine { Text(c).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color).lineLimit(3) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(r.minutesText).font(Theme.Text.cue).monospacedDigit().foregroundStyle(r.stop.on_route ? Theme.go.color : Theme.act.color)
                Text(r.sideCaption).font(Theme.Text.minimum).foregroundStyle(Theme.inkSoft.color)
            }
            Button { model.addAlongStop(r); dismiss() } label: {
                Text("Add").font(Theme.Text.cue).foregroundStyle(.white).frame(width: 72, height: Theme.Size.driveButton)
                    .background(Theme.goFill.color, in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain).accessibilityIdentifier("along-add-\(i)").accessibilityLabel("Add \(r.title) as a stop")
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain).accessibilityIdentifier("along-row-\(i)")
    }
}

extension RouteModel {
    /// Adds a stop from the sheet where it belongs in driving order (not last) and routes again, from the car's position while navigating.
    func addAlongStop(_ row: AlongRow) {
        guard route != nil else { return }
        let c = CLLocationCoordinate2D(latitude: row.stop.lat, longitude: row.stop.lon)
        let i = drivingPlace(of: c)
        let stop = Stop(coord: c, name: row.stop.name, addedMin: row.stop.on_route ? 0 : row.stop.detour_real_min, symbol: AlongSheetModel.icon(forCategory: row.stop.category))
        stops.insert(stop, at: i); stopWasAdded(stop)
        PlacesStore.shared.addRecent(Place(name: row.stop.name, coord: c))
        NSLog("ALONG_ADD name=%@ index=%d stops=%d navigating=%d", row.stop.name, i, stops.count, navigating ? 1 : 0)
        stopsChanged()
    }
}
