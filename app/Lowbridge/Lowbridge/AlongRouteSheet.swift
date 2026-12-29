import CoreLocation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeSearch
import Observation
import SwiftUI

/// NAV-25 (US-32, LB-077): the "Along your route" sheet. Chips (Gas, Coffee, Food, EV, ..., then the brands found), places ranked by the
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
        case .nothing: return "\(chip):nothing"
        case .failed: return "\(chip):failed"
        }
    }

    func select(_ chip: AlongChip, model: RouteModel) {
        task?.cancel(); token?.cancel()
        generation += 1
        let mine = generation, tok = CancelToken()
        token = tok; selected = chip; phase = .loading
        guard let a = model.alongRoute, let e = model.engine else { phase = .failed("No route to search along."); return }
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

    func close() { task?.cancel(); token?.cancel(); generation += 1; AlongSheetStatus.shared.text = "closed" }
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
    private let first: String

    init(model: RouteModel, first: String? = nil) { self.model = model; self.first = first ?? "fuel" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Along your route").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("Sorted by time added to your trip").font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color)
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
        .onAppear { if state.selected == nil { state.select(AlongSheetModel.categoryChips.first { $0.id == first } ?? AlongSheetModel.categoryChips[0], model: model) } }
        .onChange(of: model.standingStill, initial: true) { _, still in if still { stopped = true } }
        .onChange(of: model.underWay) { _, moving in if moving { stopped = false } }
        .onDisappear { state.close() }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AlongSheetModel.categoryChips + state.brands) { c in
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
        guard let r = route else { return }
        let line = r.geometry.coordinates
        func along(_ c: CLLocationCoordinate2D) -> Double { StopInsertion.alongM(lat: c.latitude, lon: c.longitude, route: line, routeLengthM: r.distance_m) }
        let c = CLLocationCoordinate2D(latitude: row.stop.lat, longitude: row.stop.lon)
        let passed = reachedUncommitted
        let natural = StopInsertion.index(newAlongM: along(c), existingAlongM: stops.map { along($0.coord) })
        let i = StopNumbering.insertionIndex(natural: natural, passed: passed, count: stops.count)  // never before a stop already reached
        stops.insert(Stop(coord: c, name: row.stop.name, addedMin: row.stop.on_route ? 0 : row.stop.detour_real_min, symbol: AlongSheetModel.icon(forCategory: row.stop.category)), at: i)
        PlacesStore.shared.addRecent(Place(name: row.stop.name, coord: c))
        NSLog("ALONG_ADD name=%@ index=%d stops=%d navigating=%d", row.stop.name, i, stops.count, navigating ? 1 : 0)
        stopsChanged()
    }
}
