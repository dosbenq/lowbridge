import CoreLocation
import LowbridgeGuidance
import LowbridgePlaces
import SwiftUI

/// The sheet before there is a route: Home, the search, or what was found. One sheet that stays up while its contents
/// change, so the map never jumps between panels.
struct BrowseSheet: View {
    var model: RouteModel
    var voice: VoicePlanner
    var results: PlaceResults
    @Binding var search: HomeSearch?
    @Binding var detent: SheetDetent
    var room: CGFloat
    /// The found places have the sheet (no card, route or error is in the way).
    var listing: Bool
    var details: (PlaceSearch.Hit) -> Void
    var browse: (HomeCategory) -> Void
    var walk: () -> Void
    var planTrip: () -> Void
    var help: () -> Void
    var onRest: (CGFloat) -> Void
    @State private var q = SearchQueryModel()
    @FocusState private var focused: Bool

    private enum Mode: Equatable { case home, search, results }
    private var mode: Mode { search != nil ? .search : listing ? .results : .home }

    var body: some View {
        BottomSheet(detent: $detent, room: room, scrollTo: mode == .results ? results.selected : nil, onRest: onRest) {
            head.padding(.horizontal, 16).padding(.bottom, 8)
        } peek: {
            switch mode {
            case .home: HomePeek(model: model, search: { search = $0 }, browse: browse, walk: walk)
            case .results:
                VStack(spacing: 6) {
                    ResultsStatus(results: results)
                    rows(0, 3)
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            case .search: EmptyView()
            }
        } rest: {
            switch mode {
            case .home: HomeRest(model: model, search: { search = $0 }, planTrip: planTrip, help: help)
            case .results:
                VStack(spacing: 6) {
                    rows(3, results.hits.count)
                    ResultsFooter(results: results, model: model)
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            case .search: found
            }
        } foot: {
            EmptyView()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(mode == .results ? "results-sheet" : "home-sheet")
        .onChange(of: mode) { old, new in
            if new == .search { detent = .full }
            else if old != .home || new == .results { detent = .mid }
        }
        .onChange(of: results.selected) { _, s in if s != nil && detent == .low { detent = .mid } }  // a pin was tapped
        .task(id: search?.id) {
            guard search != nil else { return }
            try? await Task.sleep(for: .milliseconds(100))  // the field must be on screen before it can take focus
            focused = true
        }
        .onChange(of: focused) { _, f in model.searching = f; if f { PlaceSearch.shared.prepare() } }
        .onChange(of: q.text) { _, t in if t.isEmpty { q.area = nil } }
        .task(id: q.key(open: mode == .search)) { await q.run(model: model, open: mode == .search) }
        .onDisappear { model.searching = false }
    }

    // MARK: the head

    @ViewBuilder private var head: some View {
        switch mode {
        case .home:
            field {
                Button { search = HomeSearch() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.go.color)
                        Text("Where to?").foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.leading, 18).frame(minHeight: Theme.Size.driveButton)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("where-to")
                VoiceMicButton(planner: voice).padding(.trailing, 6)  // LB-065
            }
        case .search:
            field {
                back("Cancel", id: "search-cancel") { close() }
                TextField(search.map { $0.choose == nil ? "Where to?" : $0.prompt } ?? "Where to?", text: $q.text)
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                    .onSubmit(submit)
                    .frame(minHeight: Theme.Size.driveButton)
                    .accessibilityIdentifier(search?.choose == nil ? "Search destination" : search?.prompt ?? "")
                if !q.text.isEmpty {
                    Button { q.text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").minTap() }
                        .foregroundStyle(.secondary).padding(.trailing, 6).accessibilityLabel("Clear text")
                }
            }
        case .results:
            field {
                back("Close results", id: "results-close") { results.close() }
                Button {
                    q.text = results.kind.map { $0.symbol == "magnifyingglass" ? $0.title : "" } ?? ""
                    search = HomeSearch()
                } label: {
                    Text(results.kind?.title ?? "").lineLimit(1).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Searches for something else")
            }
        }
    }

    /// The search field's shape, the same in all three.
    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .font(Theme.Text.field)
            .background(Theme.panelInset.color, in: .rect(cornerRadius: 28, style: .continuous))
    }

    private func back(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "chevron.left").font(.system(size: 18, weight: .bold)).minTap() }
            .buttonStyle(.plain).padding(.leading, 6)
            .accessibilityLabel(label).accessibilityIdentifier(id)
    }

    // MARK: what was found

    @ViewBuilder private func rows(_ from: Int, _ to: Int) -> some View {
        ForEach(Array(results.hits.enumerated()).filter { $0.offset >= from && $0.offset < to }, id: \.element.id) { i, h in
            ResultRow(index: i, hit: h, results: results, model: model, details: details).id(i)
        }
    }

    private var found: some View {
        VStack(spacing: 0) {
            if q.text.isEmpty {
                CategoryChips { q.text = $0 }.padding(.top, 4)
                PlacesList { p in pick(p.name, p.coord) }
            }
            if let note = q.note {
                Text(note).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
                if q.canRetry {
                    Button { q.retry += 1 } label: { Label("Try again", systemImage: "arrow.clockwise").font(.footnote.weight(.semibold)).frame(minHeight: Theme.Size.minTap) }
                        .accessibilityIdentifier("search-retry")
                }
            }
            ForEach(q.hits) { h in
                Button { tap(h) } label: { SearchHitRow(hit: h).padding(.vertical, 8).frame(minHeight: Theme.Size.driveButton) }
                    .buttonStyle(.plain)
                    .contextMenu { PlaceMenu(place: Place(name: h.name, coord: h.coord)) }
                Divider()
            }
            if q.text.count >= 2, let c = q.movedMap(from: model.origin) {
                Button { q.area = c } label: { Label("Search this area", systemImage: "map").font(.footnote).frame(minHeight: Theme.Size.minTap) }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private func tap(_ h: PlaceSearch.Hit) {
        if search?.choose == nil, !h.onRoute, !model.addingStop, let i = q.hits.firstIndex(where: { $0.id == h.id }) {
            results.show(q.text, q.hits, selected: i)
            close()
        } else { pick(h.name, h.coord, onRoute: h.onRoute, credit: h.credit) }
    }

    /// The keyboard's Search key: every hit on the map and in the list.
    private func submit() {
        guard search?.choose == nil, !model.addingStop, !q.hits.isEmpty, !q.hits.contains(where: \.onRoute) else {
            if !q.text.isEmpty { Task { focused = true } }  // Search must not make the keyboard vanish with nothing to show
            return
        }
        results.show(q.text, q.hits, selected: nil)
        close()
    }

    private func pick(_ name: String, _ c: CLLocationCoordinate2D, onRoute: Bool = false, credit: String? = nil) {
        if let choose = search?.choose { choose(Place(name: name, coord: c)); close(); return }  // Set Home or Work: no route
        PlacePick.shared.clear()  // a card left open would cover the new route
        close()
        results.close()
        if onRoute { model.addStop(c, name: name); return }  // a stop along the route is added to the trip
        model.setDestination(c, name: name, credit: credit)
    }

    private func close() {
        focused = false
        search = nil
        q.clear()
    }
}
