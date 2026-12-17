import CoreLocation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgePlaces
import LowbridgeRegions
import LowbridgeSearch
import LowbridgeTripPlanner
import SwiftUI

/// On-device place search (LowbridgeSearch), on its own serial queue. `nil` result: no index in Documents.
final class PlaceSearch: @unchecked Sendable {
    static var url: URL { DataFiles.url(.search) }
    struct Hit: Identifiable { var id: Int, name: String, context: String, line: String, coord: CLLocationCoordinate2D; var onRoute = false; var failed = false
        var credit: String? = nil   // LB-084: places from Overture Maps Places carry a credit line
    }
    /// The current route for "coffee on my route" (LB-063): the route, the request it was made with and the metres already driven.
    struct Along { var route: Route, request: RouteRequest, from_m: Double, engine: Engine }
    private let queue = DispatchQueue(label: "app.lowbridge.search", qos: .userInitiated)
    private var index: SearchIndex?
    private var finder: AlongRoute?  // holds `index` too: cleared with it
    private var solver: TripSolver?  // LB-065: the voice planner's solver; holds `index` too, cleared with it
    static let shared = PlaceSearch()

    /// Releases the SQLite handle (a region update or delete, #133) once any search already queued has finished.
    func close() async { await withCheckedContinuation { c in queue.async { [self] in index = nil; finder = nil; solver = nil; c.resume() } } }
    /// Opens the active region's index now rather than at the next search.
    func warm() async { await withCheckedContinuation { c in queue.async { [self] in index = try? SearchIndex(path: Self.url.path); c.resume() } } }
    /// Opens the index if it is not open yet, so the first letters typed do not wait for it.
    func prepare() { queue.async { [self] in if index == nil { index = try? SearchIndex(path: Self.url.path) } } }
    private let latest = NSLock()
    private var generation = 0
    private func nextGeneration() -> Int { latest.withLock { generation += 1; return generation } }
    private func isLatest(_ g: Int) -> Bool { latest.withLock { g == generation } }

    /// LB-065: solves a trip request on this queue (the solver is not thread safe and shares the search index). Nil: no search index.
    func solve(_ request: TripRequest, context: SolveContext, engine: Engine) async -> Result<Plan, Error>? {
        await withCheckedContinuation { c in
            queue.async { [self] in
                if index == nil { index = try? SearchIndex(path: Self.url.path) }
                guard let index else { return c.resume(returning: nil) }
                if solver == nil || solver?.engine !== engine { solver = TripSolver(engine: engine, index: index) }
                c.resume(returning: Result { try solver!.solve(request, context: context) })
            }
        }
    }

    /// With `along` and a typed phrase such as "coffee on my route": the stops that add the fewest minutes to that route instead.
    func search(_ text: String, near: CLLocationCoordinate2D?, along: Along? = nil) async -> [Hit]? {
        let g = nextGeneration()
        return await withCheckedContinuation { c in
            queue.async { [self] in
                guard isLatest(g) else { return c.resume(returning: []) }  // a newer keystroke is waiting: do not search for this one
                if index == nil { index = try? SearchIndex(path: Self.url.path) }
                guard let index else { return c.resume(returning: nil) }
                if let a = along, let q = AlongRouteQuery.parse(text) {
                    if finder == nil || finder?.engine !== a.engine { finder = AlongRoute(engine: a.engine, index: index) }
                    let r = try? finder?.stopsAlongRoute(route: a.route, query: q, n: 5, maxDetourMin: 10, request: a.request,
                                                         alongRangeM: a.from_m > 0 ? a.from_m...a.route.distance_m : nil)
                    return c.resume(returning: (r?.stops ?? []).map { s in
                        let mi = s.distance_along_route_m / 1609.344
                        return Hit(id: s.id, name: s.name, context: "", line: "\(s.detourLabel) · \(s.categoryLabel ?? q.label) · \(String(format: "%.1f", mi)) mi ahead",
                                   coord: .init(latitude: s.lat, longitude: s.lon), onRoute: true)
                    })
                }
                let q = SearchQuery(text: text, focus: near.map { LowbridgeSearch.Coordinate(lat: $0.latitude, lon: $0.longitude) }, limit: 6)
                let hits: [LowbridgeSearch.SearchResult]
                do { hits = try index.search(q).results } catch {
                    // LB-079: a failing query used to look like "No matches"; log it and show it as an error.
                    NSLog("SEARCH_ERROR %@: %@", text, "\(error)")
                    return c.resume(returning: [Hit(id: -1, name: "Search failed", context: "", line: "\(error)", coord: .init(), failed: true)])
                }
                let lines = ResultLines.secondaryLines(for: hits)  // town / nearest place; duplicates always differ
                c.resume(returning: zip(hits, lines).map { h, line in
                    Hit(id: h.id, name: h.name, context: h.context, line: line, coord: .init(latitude: h.location.lat, longitude: h.location.lon),
                        credit: h.attribution)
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

    private func pick(_ name: String, _ c: CLLocationCoordinate2D, onRoute: Bool = false, credit: String? = nil) {
        if onRoute { text = ""; hits = []; focused = false; model.addStop(c, name: name); return }  // a stop along the route is added to the trip
        text = model.addingStop ? "" : name; hits = []; focused = false  // a stop adds to the route, the field starts over
        model.setDestination(c, name: name, credit: credit)  // routes to addStop() while adding a stop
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
                    Button { pick(h.name, h.coord, onRoute: h.onRoute, credit: h.credit) } label: {
                        VStack(alignment: .leading) {
                            Text(h.name).foregroundStyle(.primary)
                            Text(h.line).font(.caption).foregroundStyle(.secondary)
                            if let c = h.credit { Text(c).font(.caption2).foregroundStyle(.tertiary) }  // LB-084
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
        .onChange(of: focused) { _, f in model.searching = f; if f { Self.places.prepare() } }
        .onChange(of: model.destinationName) { _, name in if name == nil { text = "" } }  // cleared or long-pressed
        .task(id: "\(text)|\(focused)|\(WorldCoverage.shared.viewOutside)") {  // WW-19: also when the map moves out of or into the coverage
            if focused, WorldCoverage.shared.viewOutside { hits = []; note = OutsideCoverage.search; return }  // no search data outside the coverage
            guard text.count >= 2, focused else { hits = []; note = nil; return }
            try? await Task.sleep(for: .milliseconds(150))  // debounce typing
            guard !Task.isCancelled else { return }
            let a = model.alongRoute, e = model.engine
            let r = await Self.places.search(text, near: model.origin ?? WorldCoverage.shared.mapCenter, along: a.flatMap { x in e.map { .init(route: x.route, request: x.request, from_m: x.from_m, engine: $0) } })
            guard !Task.isCancelled else { return }
            if let f = r?.first(where: \.failed) { hits = []; note = "\(f.name): \(f.line)"; return }
            hits = r ?? []
            note = r == nil ? "Search index missing: run app/scripts/sim_data.sh" : (r!.isEmpty ? (AlongRouteQuery.parse(text) != nil ? (model.route == nil ? "No route yet" : "Nothing on your route") : "No matches") : nil)
        }
    }
}

/// Search latency on the device (`-searchBench YES`, results/ww/search-1.4-publish.md): runs the queries of
/// Documents/searchbench/cases.jsonl (lines with `q` and `focus`) through `SearchIndex` as the search bar calls it (limit 6),
/// once per index and pass: the installed index, then every `*.sqlite` in Documents/searchbench/. Times go to
/// Documents/bench/search-latency.json. The installed files are only read. `-searchBenchCleanup YES` removes Documents/searchbench.
enum SearchBench {
    static func runIfRequested() {
        let d = UserDefaults.standard, dir = URL.documentsDirectory.appending(path: "searchbench")
        if d.bool(forKey: "searchBenchCleanup") { try? FileManager.default.removeItem(at: dir); return }
        guard d.bool(forKey: "searchBench") else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        let t = Thread { run(dir) }
        t.qualityOfService = .userInitiated
        t.start()
    }

    static func run(_ dir: URL) {
        let out = URL.documentsDirectory.appending(path: "bench/search-latency.json")
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        var report: [String: Any] = ["finished": false, "model": CellBench.machine(), "system": ProcessInfo.processInfo.operatingSystemVersionString,
                                     "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled, "thermalStart": ProcessInfo.processInfo.thermalState.rawValue]
        func write() {
            if let j = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) { try? j.write(to: out, options: .atomic) }
        }
        write()
        Thread.sleep(forTimeInterval: 25)  // let the map and the route engine finish loading
        do {
            let cases = try String(contentsOf: dir.appending(path: "cases.jsonl"), encoding: .utf8).split(separator: "\n").map {
                line -> SearchQuery in
                let c = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
                let f = (c["focus"] as? [Double]).map { LowbridgeSearch.Coordinate(lat: $0[0], lon: $0[1]) }
                return SearchQuery(text: c["q"] as! String, focus: f, limit: 6)
            }
            let side = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".sqlite") }.sorted()
            let indexes = [("installed", DataFiles.url(.search))] + side.map { ($0, dir.appending(path: $0)) }
            var runs: [[String: Any]] = []
            for pass in 1...max(1, UserDefaults.standard.integer(forKey: "searchBenchPasses")) {
                for (name, url) in indexes {
                    let index = try SearchIndex(path: url.path)
                    _ = try index.search(SearchQuery(text: "warm up query", limit: 1))
                    var wall: [Double] = [], cpu: [Double] = [], empty = 0, errors = 0
                    for q in cases {
                        autoreleasepool {
                            let w = DispatchTime.now().uptimeNanoseconds, c = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                            do { if try index.search(q).results.isEmpty { empty += 1 } } catch { errors += 1 }
                            cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c) / 1e6)
                            wall.append(Double(DispatchTime.now().uptimeNanoseconds - w) / 1e6)
                        }
                    }
                    runs.append(["index": name, "pass": pass, "wall_ms": wall, "cpu_ms": cpu, "empty": empty, "errors": errors,
                                 "thermal": ProcessInfo.processInfo.thermalState.rawValue])
                    report["runs"] = runs
                    write()
                }
            }
        } catch { report["error"] = "\(error)" }
        report["finished"] = true
        write()
    }
}
