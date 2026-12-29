import CoreLocation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgePlaces
import LowbridgeRegions
import LowbridgeSearch
import LowbridgeTripPlanner
import SwiftUI

/// NAV-4: the published US search shards this build reads: `<bucket>/search/<version>/`, through the same HTTP range reader and disk cache as
/// the map tiles and graph cells. `-searchbase <url>` points it at another host, `-searchversion <v>` at another set.
enum SearchShards {
    static let defaultVersion = "us-20261217-v1"
    static let cacheMB: Int64 = 400
    private static let base = UserDefaults.standard.string(forKey: "searchbase").flatMap { URL(string: $0) } ?? TileSource.baseURL
    // its own folder: the map's cache drops everything that is not the basemap's version when the basemap changes
    private static let cache = TileDiskCache(directory: URL.cachesDirectory.appending(path: "searchcache", directoryHint: .isDirectory), limitBytes: cacheMB << 20,
                                             pinnedDirectory: OfflineStorage.root.appending(path: "search", directoryHint: .isDirectory))

    /// More house numbers, one file per source: `<bucket>/addresses/<version>/`. `-addressversion <v>` reads another set, and the setting
    /// `addressSourcesOff` ("fl-lee,ma-statewide") leaves sources out on this phone.
    static let defaultAddressVersion = "us-20261222-v1"
    static let addresses: AddressLayers = {
        let d = UserDefaults.standard, v = d.string(forKey: "addressversion") ?? defaultAddressVersion
        let root = base.appending(path: "addresses/\(v)"), off = Set((d.string(forKey: "addressSourcesOff") ?? "").split(separator: ",").map(String.init))
        return AddressLayers(version: "addresses-\(v)", cache: cache, off: off) { HTTPByteSource(url: root.appending(path: $0), version: "addresses/\(v)") }
    }()
    static let archive: ShardArchive = {
        let d = UserDefaults.standard, v = d.string(forKey: "searchversion") ?? defaultVersion
        let root = base.appending(path: "search/\(v)")
        return ShardArchive(version: v, cache: cache) { HTTPByteSource(url: root.appending(path: $0), version: "search/\(v)") }
    }()
}

/// Place search for the app: `PlaceFinder` over the installed region's index, the US shards and the bundled place list.
final class PlaceSearch: @unchecked Sendable {
    static var url: URL { DataFiles.url(.search) }
    struct Hit: Identifiable, Sendable { var id: Int, name: String, context: String, line: String, coord: CLLocationCoordinate2D; var onRoute = false; var failed = false
        var credit: String? = nil   // LB-084: places from Overture Maps Places carry a credit line
        var distance: String? = nil
        var charger: String? = nil  // a charger's plugs and speed as far as the data has them
    }
    struct Hits: Sendable { var hits: [Hit]; var isComplete = true, isLayerMissing = false }
    /// The current route for "coffee on my route" (LB-063): the route, the request it was made with and the metres already driven.
    struct Along { var route: Route, request: RouteRequest, from_m: Double, engine: Engine }
    let finder = PlaceFinder(archive: SearchShards.archive, addresses: SearchShards.addresses)
    /// Along-route stops and voice trips: the solvers are not thread safe and take long, so they stay off the finder's own queue.
    private let queue = DispatchQueue(label: "app.lowbridge.search", qos: .userInitiated)
    private let lock = NSLock()
    private var opening: Task<Void, Never>?
    static let shared = PlaceSearch()

    /// Releases the region's index file (a region update or delete, #133) once any search already running has finished.
    func close() async {
        lock.withLock { opening = Task {} }   // stays closed until `warm()`
        await finder.setInstalled(path: nil)
        await withCheckedContinuation { c in queue.async { c.resume() } }
    }
    /// Opens the active region's index now rather than at the next search.
    func warm() async { lock.withLock { opening = nil }; await opened() }
    /// Opens the index if it is not open yet, so the first letters typed do not wait for it.
    func prepare() { Task { await opened(); _ = try? await SearchShards.archive.manifest() } }
    func opened() async {
        let t = lock.withLock { () -> Task<Void, Never> in
            if let t = opening { return t }
            let t = Task { [finder] in let u = Self.url; await finder.setInstalled(path: FileManager.default.fileExists(atPath: u.path) ? u.path : nil) }
            opening = t
            return t
        }
        await t.value
    }

    /// LB-065: solves a trip request on `region` (the installed graph, when it covers the trip) or graph cells. Nil: there is no
    /// search data for where it is.
    func solve(_ request: TripRequest, context: SolveContext, region: Engine?, cancel: CancelToken) async -> Result<Plan, Error>? {
        await opened()
        let here = context.currentLocation.map { LowbridgeSearch.Coordinate(lat: $0.lat, lon: $0.lon) }
        let queries = [request.origin, request.destination].compactMap { $0?.query } + request.stops.map(\.query)
        var named = finder.places(in: queries, focus: here)
        // A town is taken from the bundled place list. Another place beyond the ground around the start ("the Biltmore Estate") is
        // found by the search bar's own search.
        let places = [request.origin, request.destination].compactMap { $0 }.filter { $0.kind == .place }.map(\.query)
            + request.stops.filter { $0.kind == .place }.map(\.query)
        var context = context
        for q in places {
            let key = q.lowercased().trimmingCharacters(in: .whitespaces)
            if context.savedPlaces[key] != nil { continue }
            if let t = finder.town(named: q, focus: here) {
                context.towns[key] = KnownTown(name: t.name, state: t.state, lat: t.location.lat, lon: t.location.lon)
                named.append(t.location)
            } else {
                let found = try? await finder.search(SearchQuery(text: q, focus: here, limit: 3))
                named += found?.results.map(\.location) ?? []
            }
        }
        named += queries.compactMap { context.savedPlaces[$0.lowercased()] }.map { LowbridgeSearch.Coordinate(lat: $0.lat, lon: $0.lon) }
        guard let index = try? await finder.index(around: (here.map { [$0] } ?? []) + named, km: PlaceFinder.homeKm), !index.parts.isEmpty else { return nil }
        let cells: ((RouteRequest) -> TripAnswer)? = CellDirections.enabled ? { CellDirections.shared.tripAnswer($0, cancel: cancel) } : nil
        let box = (region?.graph.metadata["bbox"] as? [NSNumber])?.map(\.doubleValue)
        let roads = RegionOrCellRoads(region: region, inRegion: { points in
            guard let b = box, b.count == 4 else { return true }
            return points.allSatisfy { $0.lon >= b[0] && $0.lat >= b[1] && $0.lon <= b[2] && $0.lat <= b[3] }
        }, cells: cells)
        nonisolated(unsafe) let known = context, routing = roads  // used on `queue` only, one solve at a time
        return await withCheckedContinuation { c in
            queue.async { [self] in
                let solver = TripSolver(roads: routing, index: index, indexAlong: { self.indexAlong($0) })
                c.resume(returning: Result { try solver.solve(request, context: known) })
            }
        }
    }

    private final class IndexBox: @unchecked Sendable { var index: SearchIndex? }

    /// The search data along `route` for the solver's stop search: the first `alongWindowM` of it, loaded while the solver waits.
    /// Only from `queue` (it blocks).
    private func indexAlong(_ route: Route) -> SearchIndex? {
        let points = Self.points(along: route, from: 0)
        let box = IndexBox(), done = DispatchSemaphore(value: 0)
        Task.detached { [finder] in
            box.index = try? await finder.index(around: points, km: 8)
            done.signal()
        }
        done.wait()
        return box.index.flatMap { $0.parts.isEmpty ? nil : $0 }
    }

    /// A point every 8 km of `route`, from `from_m` to `ahead` metres past it: where the search data for stops is loaded.
    private static func points(along route: Route, from from_m: Double, ahead: Double = PlaceSearch.alongWindowM) -> [LowbridgeSearch.Coordinate] {
        let end = min(route.distance_m, from_m + ahead)
        var points: [LowbridgeSearch.Coordinate] = [], m = 0.0, next = from_m, last: LowbridgeSearch.Coordinate?
        for p in route.geometry.coordinates {
            let c = LowbridgeSearch.Coordinate(lat: p[1], lon: p[0])
            if let l = last { m += CLLocation(latitude: l.lat, longitude: l.lon).distance(from: CLLocation(latitude: c.lat, longitude: c.lon)) }
            last = c
            if m > end + 8000 { break }
            if m >= next { points.append(c); next = m + 8000 }
        }
        return points
    }

    /// Parks in walking range, nearest first (the Walk tile). Nil: the search data around the point could not be had.
    func parks(near c: CLLocationCoordinate2D, withinM: Double) async -> [Hit]? {
        await opened()
        do {
            return try await finder.parks(near: .init(lat: c.latitude, lon: c.longitude), withinM: withinM).map(Self.hits)
        } catch {
            NSLog("SEARCH_ERROR parks: %@", "\(error)")
            return nil
        }
    }

    /// With `along` and a typed phrase such as "coffee on my route": the stops that add the fewest minutes to that route instead.
    /// `update` gets what is on the phone already while the rest is fetched.
    func search(_ text: String, near: CLLocationCoordinate2D?, limit: Int = 6, along: Along? = nil, update: @escaping @Sendable (Hits) -> Void = { _ in }) async -> Hits {
        await opened()
        if let a = along, let q = AlongRouteQuery.parse(text) { return await alongRoute(a, q) }
        let q = SearchQuery(text: text, focus: near.map { LowbridgeSearch.Coordinate(lat: $0.latitude, lon: $0.longitude) }, limit: limit)
        do {
            let r = try await finder.search(q) { update(Hits(hits: Self.hits($0.results), isComplete: false)) }
            return Hits(hits: Self.hits(r.results), isComplete: r.isComplete, isLayerMissing: r.isLayerMissing)
        } catch is CancellationError { return Hits(hits: []) } catch {
            // LB-079: a failing query used to look like "No matches"; log it and show it as an error.
            NSLog("SEARCH_ERROR %@: %@", text, "\(error)")
            return Hits(hits: [Hit(id: -1, name: "Search failed", context: "", line: "\(error)", coord: .init(), failed: true)])
        }
    }

    private static func hits(_ r: [LowbridgeSearch.SearchResult]) -> [Hit] {
        zip(r, ResultLines.secondaryLines(for: r)).map { h, line in  // town / nearest place; duplicates always differ
            Hit(id: h.id, name: h.name, context: h.context, line: line, coord: .init(latitude: h.location.lat, longitude: h.location.lon),
                credit: h.attribution, distance: h.distanceLabel,
                charger: h.poi?.amenity == "charging_station" ? ChargerInfo.line(ChargerDirectory.info(osm: h.osm)) : nil)
        }
    }

    /// NAV-25: what a search along the route answered. `failed` is an error to show; `noData` is no search data for the road ahead.
    enum AlongOutcome: Sendable {
        case stops([AlongRouteStop], shardsMs: Double, searchMs: Double)
        case noData
        case failed(String)
    }
    /// The stretch of the route searched at most: shards, candidates and detours grow with it.
    static let alongWindowM = 150 * 1609.344

    /// The best `n` stops of `q` along the route ahead (the next `alongWindowM` of it), by minutes added. Cancelling `cancel` ends the
    /// detour search early and returns `.stops([])`; the queue is serial, so a stale search must not hold the next one.
    func alongStops(_ a: Along, _ q: StopQuery, n: Int = 5, cancel: CancelToken = CancelToken()) async -> AlongOutcome {
        await opened()
        // the shards along the road ahead
        let points = Self.points(along: a.route, from: a.from_m)
        let end = min(a.route.distance_m, a.from_m + Self.alongWindowM)
        let t0 = DispatchTime.now().uptimeNanoseconds
        let index: SearchIndex
        do {
            let i = try await finder.index(around: points, km: 8)
            guard !i.parts.isEmpty else { return .noData }
            index = i
        } catch is CancellationError { return .stops([], shardsMs: 0, searchMs: 0) } catch { return .failed("\(error)") }
        let t1 = DispatchTime.now().uptimeNanoseconds
        return await withCheckedContinuation { c in
            queue.async {
                if cancel.isCancelled { return c.resume(returning: .stops([], shardsMs: 0, searchMs: 0)) }
                do {
                    let r = try AlongRoute(engine: a.engine, index: index).stopsAlongRoute(route: a.route, query: q, n: n, maxDetourMin: 10, request: a.request,
                                                                                         alongRangeM: a.from_m...end, cancel: cancel)
                    c.resume(returning: .stops(r.stops, shardsMs: Double(t1 - t0) / 1e6, searchMs: r.timing.totalMs))
                } catch let e as RouteError where e.code == "cancelled" { c.resume(returning: .stops([], shardsMs: 0, searchMs: 0))
                } catch { c.resume(returning: cancel.isCancelled ? .stops([], shardsMs: 0, searchMs: 0) : .failed("\(error)")) }
            }
        }
    }

    /// What a look at the exits ahead answered; the cases mean what `AlongOutcome`'s do.
    enum ExitOutcome: Sendable {
        case exits([ExitStops])
        case noData
        case failed(String)
    }

    /// The gas, food and rest area at each freeway exit ahead (`AlongRoute.exitStops`). Cancelled answers an empty list.
    func exitStops(_ a: Along, cancel: CancelToken) async -> ExitOutcome {
        await opened()
        let index: SearchIndex
        do {
            let i = try await finder.index(around: Self.points(along: a.route, from: a.from_m, ahead: AlongRoute.exitWindowM), km: 8)
            guard !i.parts.isEmpty else { return .noData }
            index = i
        } catch is CancellationError { return .exits([]) } catch { return .failed("\(error)") }
        return await withCheckedContinuation { c in
            queue.async {
                if cancel.isCancelled { return c.resume(returning: .exits([])) }
                do {
                    let found = try AlongRoute(engine: a.engine, index: index).exitStops(route: a.route, fromM: a.from_m, request: a.request, cancel: cancel)
                    c.resume(returning: .exits(found))
                } catch { c.resume(returning: cancel.isCancelled ? .exits([]) : .failed("\(error)")) }
            }
        }
    }

    private func alongRoute(_ a: Along, _ q: StopQuery) async -> Hits {
        guard case .stops(let stops, _, _) = await alongStops(a, q) else { return Hits(hits: [], isComplete: false) }
        return Hits(hits: stops.map { s in
            let mi = s.distance_along_route_m / 1609.344
            return Hit(id: s.id, name: s.name, context: "", line: "\(s.detourLabel) · \(s.categoryLabel ?? q.label) · \(String(format: "%.1f", mi)) mi ahead",
                       coord: .init(latitude: s.lat, longitude: s.lon), onRoute: true,
                       charger: s.category == "ev_charging" ? ChargerInfo.line(ChargerDirectory.info(osm: s.osm)) : nil)
        })
    }
}

extension PlaceSearch.Hit {
    /// The second line without the distance, which the lists show in their own trailing column.
    var lineWithoutDistance: String {
        guard let d = distance, line.hasSuffix(d) else { return line }
        return String(line.dropLast(d.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ·,"))
    }
}

/// Search field at the top of the map; picking a result sets the destination.
struct SearchBar: View {
    var model: RouteModel
    /// Opened from Home: the keyboard comes up, `initialText` is searched, and `onDone` closes the search.
    var autoFocus = false
    var initialText = ""
    var onDone: (() -> Void)?
    /// Set Home or Work: the pick goes here and no route is made.
    var choose: ((Place) -> Void)?
    var prompt = "Search destination"
    /// Show what was found as pins and a list (the typed text, the hits, the one tapped).
    var results: ((String, [PlaceSearch.Hit], Int?) -> Void)?
    @State private var text = ""
    @State private var hits: [PlaceSearch.Hit] = []
    @State private var note: String?
    @State private var area: CLLocationCoordinate2D?  // "Search this area": around the map's centre instead of the user
    @State private var canRetry = false
    @State private var retry = 0
    @FocusState private var focused: Bool
    /// The list under the field. A search opened from Home keeps it when the keyboard goes: there is nothing else on screen.
    private var open: Bool { focused || onDone != nil }
    private static let places = PlaceSearch.shared

    private func pick(_ name: String, _ c: CLLocationCoordinate2D, onRoute: Bool = false, credit: String? = nil) {
        if let choose { hits = []; focused = false; choose(Place(name: name, coord: c)); onDone?(); return }
        defer { onDone?() }
        PlacePick.shared.clear()  // a card left open would cover the new route
        if onRoute { text = ""; hits = []; focused = false; model.addStop(c, name: name); return }  // a stop along the route is added to the trip
        text = model.addingStop ? "" : name; hits = []; focused = false  // a stop adds to the route, the field starts over
        model.setDestination(c, name: name, credit: credit)  // routes to addStop() while adding a stop
    }

    /// The map's centre when it is somewhere else than where results are looked for (over 5 km).
    private var movedMap: CLLocationCoordinate2D? {
        guard let c = WorldCoverage.shared.mapCenter, let from = area ?? model.origin else { return nil }
        return CLLocation(latitude: c.latitude, longitude: c.longitude).distance(from: CLLocation(latitude: from.latitude, longitude: from.longitude)) > 5000 ? c : nil
    }

    private var dropdown: some View {
        VStack(spacing: 0) {
            if open, text.isEmpty { CategoryChips { text = $0 } }
            if open, text.isEmpty { PlacesList { p in pick(p.name, p.coord) } }
            if open, let note {
                Text(note).font(.footnote).foregroundStyle(.secondary).padding(.bottom, canRetry ? 0 : 8)
                if canRetry { Button { retry += 1 } label: { Label("Try again", systemImage: "arrow.clockwise").font(.footnote.weight(.semibold)).frame(minHeight: Theme.Size.minTap) }.accessibilityIdentifier("search-retry") }
            }
            if open, !hits.isEmpty {
                Divider()
                ForEach(hits) { h in
                    Button {
                        if let results, choose == nil, !h.onRoute, !model.addingStop, let i = hits.firstIndex(where: { $0.id == h.id }) {
                            let typed = text, found = hits
                            focused = false; results(typed, found, i); onDone?()
                        } else { pick(h.name, h.coord, onRoute: h.onRoute, credit: h.credit) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(h.name).foregroundStyle(.primary)
                            HStack {
                                Text(h.lineWithoutDistance)
                                if let d = h.distance { Spacer(); Text(d).monospacedDigit() }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            if let c = h.charger { Text(c).font(.caption).foregroundStyle(.secondary) }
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
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(model.addingStop ? "Search for a stop" : prompt, text: $text)
                    .onSubmit {  // the keyboard's Search key: every hit on the map and in the list
                        guard let results, choose == nil, !model.addingStop, !hits.isEmpty, !hits.contains(where: \.onRoute) else {
                            if onDone == nil, !text.isEmpty { Task { focused = true } }  // Search must not make the list vanish
                            return
                        }
                        results(text, hits, nil); onDone?()
                    }
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundStyle(.secondary) }
                if open {  // the panel below is hidden while searching: this is the way back
                    Button("Cancel") { text = ""; hits = []; note = nil; model.addingStop = false; focused = false; onDone?() }
                }
            }
            .padding(10)
            ViewThatFits(in: .vertical) { dropdown; ScrollView { dropdown } }  // scrolls when the keyboard leaves too little room
            if open, text.count >= 2, let c = movedMap {
                Button { area = c } label: { Label("Search this area", systemImage: "map").font(.footnote).padding(.vertical, 8) }
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .task {
            guard autoFocus else { return }
            text = initialText
            try? await Task.sleep(for: .milliseconds(100))  // the field must be on screen before it can take focus
            focused = true
        }
        .onDisappear { model.searching = false }
        .onChange(of: focused) { _, f in model.searching = f; if f { Self.places.prepare() } }
        .onChange(of: model.destinationName) { _, name in if name == nil { text = "" } }  // cleared or long-pressed
        .onChange(of: text) { _, t in if t.isEmpty { area = nil } }
        .task(id: "\(retry)|\(text)|\(focused)|\(WorldCoverage.shared.viewOutside)|\(area?.latitude ?? 0),\(area?.longitude ?? 0)") {  // WW-19: also when the map moves out of or into the coverage
            canRetry = false
            if open, WorldCoverage.shared.viewOutside { hits = []; note = OutsideCoverage.search; return }  // no search data outside the coverage
            guard text.count >= 2, open else { hits = []; note = nil; return }
            try? await Task.sleep(for: .milliseconds(150))  // debounce typing
            guard !Task.isCancelled else { return }
            let a = model.alongRoute, e = model.engine
            let typed = text, near = area ?? model.origin ?? WorldCoverage.shared.mapCenter
            let r = await Self.places.search(typed, near: near, along: a.flatMap { x in e.map { .init(route: x.route, request: x.request, from_m: x.from_m, engine: $0) } }) { part in
                Task { @MainActor in if typed == text, open, !part.hits.isEmpty { hits = part.hits; note = nil } }  // on the phone already; the rest is on its way
            }
            guard !Task.isCancelled else { return }
            if let f = r.hits.first(where: \.failed) { hits = []; note = f.name; canRetry = true; return }  // the error itself is in the log
            canRetry = !r.isComplete && !r.isLayerMissing && AlongRouteQuery.parse(typed) == nil
            hits = r.hits
            if r.isLayerMissing { note = "Only cities, states and ZIP codes can be searched right now" }  // the search layer is optional, the place list is in the app
            else if !r.hits.isEmpty { note = r.isComplete ? nil : "No connection: showing what is on this phone" }
            else if AlongRouteQuery.parse(typed) != nil { note = model.route == nil ? "No route yet" : "Nothing on your route" }
            else { note = r.isComplete ? "No matches" : "No connection, and nothing on this phone matches" }
        }
    }
}

/// Kinds of stops to tap instead of typing; each is a phrase `StopCategories` knows, so it is the same search as typing it.
private struct CategoryChips: View {
    var pick: (String) -> Void
    private static let chips = [("Gas", "fuelpump.fill", "gas station"), ("Food", "fork.knife", "restaurant"), ("Coffee", "cup.and.saucer.fill", "coffee"),
                                ("Parking", "parkingsign", "parking"), ("Hotels", "bed.double.fill", "hotel"), ("EV charging", "bolt.car.fill", "ev charging"),
                                ("Rest areas", "toilet.fill", "rest area"), ("Pharmacy", "cross.case.fill", "pharmacy")]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.chips, id: \.0) { label, icon, phrase in
                    Button { pick(phrase) } label: { Label(label, systemImage: icon).font(.footnote).padding(.horizontal, 10).padding(.vertical, 7) }
                        .buttonStyle(.plain).background(.quaternary, in: .capsule)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 8)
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
