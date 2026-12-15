import CoreLocation
import LowbridgePlaces
import LowbridgeSearch
import SwiftUI

/// On-device place search (LowbridgeSearch), on its own serial queue. `nil` result: no index in Documents.
final class PlaceSearch: @unchecked Sendable {
    static var url: URL { DataFiles.url(.search) }
    struct Hit: Identifiable { var id: Int, name: String, context: String, line: String, coord: CLLocationCoordinate2D }
    private let queue = DispatchQueue(label: "app.lowbridge.search", qos: .userInitiated)
    private var index: SearchIndex?
    static let shared = PlaceSearch()

    /// Releases the SQLite handle (a region update or delete, #133) once any search already queued has finished.
    func close() async { await withCheckedContinuation { c in queue.async { [self] in index = nil; c.resume() } } }
    /// Opens the active region's index now rather than at the next search.
    func warm() async { await withCheckedContinuation { c in queue.async { [self] in index = try? SearchIndex(path: Self.url.path); c.resume() } } }

    func search(_ text: String, near: CLLocationCoordinate2D?) async -> [Hit]? {
        await withCheckedContinuation { c in
            queue.async { [self] in
                if index == nil { index = try? SearchIndex(path: Self.url.path) }
                guard let index else { return c.resume(returning: nil) }
                let q = SearchQuery(text: text, focus: near.map { Coordinate(lat: $0.latitude, lon: $0.longitude) }, limit: 6)
                let hits = (try? index.search(q).results) ?? []
                let lines = ResultLines.secondaryLines(for: hits)  // town / nearest place; duplicates always differ
                c.resume(returning: zip(hits, lines).map { h, line in
                    Hit(id: h.id, name: h.name, context: h.context, line: line, coord: .init(latitude: h.location.lat, longitude: h.location.lon))
                })
            }
        }
    }
}

/// Search field at the top of the map; picking a result sets the destination.
struct SearchBar: View {
    var model: RouteModel
    @State private var text = ""
    @State private var hits: [PlaceSearch.Hit] = []
    @State private var note: String?
    @FocusState private var focused: Bool
    private static let places = PlaceSearch.shared

    private func pick(_ name: String, _ c: CLLocationCoordinate2D) {
        text = model.addingStop ? "" : name; hits = []; focused = false  // a stop adds to the route, the field starts over
        model.setDestination(c, name: name)  // routes to addStop() while adding a stop
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(model.addingStop ? "Search for a stop" : "Search destination", text: $text)
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundStyle(.secondary) }
                if focused, model.addingStop {  // the card is folded while searching, so its Add stop / cancel button is hidden
                    Button("Cancel") { text = ""; hits = []; note = nil; model.addingStop = false; focused = false }
                }
            }
            .padding(10)
            if focused, text.isEmpty { PlacesList { p in pick(p.name, p.coord) } }
            if focused, let note { Text(note).font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8) }
            if focused, !hits.isEmpty {
                Divider()
                ForEach(hits) { h in
                    Button { pick(h.name, h.coord) } label: {
                        VStack(alignment: .leading) {
                            Text(h.name).foregroundStyle(.primary)
                            Text(h.line).font(.caption).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { PlaceMenu(place: Place(name: h.name, coord: h.coord)) }
                }
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .onChange(of: focused) { _, f in model.searching = f }
        .onChange(of: model.destinationName) { _, name in if name == nil { text = "" } }  // cleared or long-pressed
        .task(id: text) {
            guard text.count >= 2, focused else { hits = []; note = nil; return }
            try? await Task.sleep(for: .milliseconds(150))  // debounce typing
            guard !Task.isCancelled else { return }
            let r = await Self.places.search(text, near: model.origin)
            guard !Task.isCancelled else { return }
            hits = r ?? []
            note = r == nil ? "Search index missing: run app/scripts/sim_data.sh" : (r!.isEmpty ? "No matches" : nil)
        }
    }
}
