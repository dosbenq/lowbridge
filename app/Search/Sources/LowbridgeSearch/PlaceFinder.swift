import Foundation
import LowbridgeRegions

/// Search anywhere in the US: the one entry point for the app (docs/interfaces/search.md, "Shards"). It works out which shards a query needs,
/// fetches those that are not on the phone, and ranks everything with `SearchIndex`, the same code as for a whole region.
///
/// Its sources, any of which may be missing: an installed region's index file (used where the user is in that region, so nothing is
/// fetched there), the shards of the published US set, the address layers, and the bundled `Gazetteer` and `Landmarks`. Thread-safe; results come back on no particular thread.
public final class PlaceFinder: @unchecked Sendable {
    public struct Answer: Sendable {
        public var results: [SearchResult]
        /// False while shards are still being fetched, and in the last answer when some could not be (no connection).
        public var isComplete: Bool
        /// Shards searched, and how many of them this query had to fetch.
        public var shards = 0, fetched = 0
        /// True when the server answered but has no search data (the search layer is not published): only the place list, and an installed
        /// region if there is one, were searched. False without a connection.
        public var isLayerMissing = false
    }

    public static let homeKm = 25.0
    static let nearKm = 8.0, wideKm = 60.0, townKm = 6.0, sameAreaM = 40_000.0, parallel = 6, openLimit = 96

    public let archive: ShardArchive?, addresses: AddressLayers?
    private let set: ShardSet?
    let gazetteer: Gazetteer?   // NAV-21: ReverseLookup.swift reads it
    private let landmarks: LandmarksLoad?
    private let queue = DispatchQueue(label: "app.lowbridge.search.us", qos: .userInitiated)
    // on `queue`
    private var open: [ShardSet.Ref: (part: SearchPart, used: Int)] = [:]
    private var clock = 0
    private var installed: SearchIndex?
    private var stateNear: (at: Coordinate, state: String?)?
    // under `lock`
    private let lock = NSLock()
    private var manifestFailed = Date.distantPast, layerMissing = false

    /// `addresses`: more house numbers, one file per source; nil to search without them. `landmarks`: reads the well-known places,
    /// called once on a background thread; nil to search without them.
    public init(archive: ShardArchive?, addresses: AddressLayers? = nil, gazetteer: Gazetteer? = .bundled,
                landmarks: (@Sendable () -> Landmarks?)? = { Landmarks.bundled }) {
        self.archive = archive; self.addresses = addresses; self.gazetteer = gazetteer; self.landmarks = landmarks.map(LandmarksLoad.init)
        set = archive.map { ShardSet(base: $0, layers: addresses) }
    }

    /// The installed region's index file, or nil when there is none or it is about to be replaced. Returns once no search uses the old one.
    public func setInstalled(path: String?) async {
        await onQueue { self.installed = path.flatMap { try? SearchIndex(path: $0) } }
    }

    // MARK: search

    /// `update` gets what the data already on the phone gives, when something has to be fetched first; the returned answer is the final one.
    /// `q.focus` is the user's location or the map centre: results are around it unless the text names another place.
    public func search(_ q: SearchQuery, update: @Sendable (Answer) -> Void = { _ in }) async throws -> Answer {
        let words = SearchIndex.queryWords(SearchIndex.cleanText(q.text, states: []))
        guard q.category != nil || !words.words.isEmpty else { return Answer(results: [], isComplete: true) }
        let limit = q.limit ?? 10
        let plan = await onQueue { self.plan(q, words) }
        let ready = await manifestReady { if let a = try? await self.answer(plan, q, words, limit, home: plan.homeKeys([]), far: [], complete: false) { update(a) } }

        // 1. around the user, unless the text says that it means somewhere else
        var fetched = 0, homeKeys: [ShardSet.Ref] = [], farKeys: [ShardSet.Ref] = []
        // A search typed before the well-known places are read: what the phone has at once, then wait, so they still come first.
        if let landmarks, landmarks.isReading, usesLandmarks(q) || asksForMalls(q) {
            if let a = try? await answer(plan, q, words, limit, home: plan.homeKeys(keys(near: plan.focus, km: Self.homeKm)), far: [], complete: false),
               !a.results.isEmpty { update(a) }
            await landmarks.wait()
            try Task.checkCancellation()
        }
        var complete = ready || plan.onlyInstalled
        func load(_ keys: [ShardSet.Ref]) async throws {
            guard let set else { return }
            let missing = keys.filter { set.cached($0) == nil }
            guard !missing.isEmpty else { return }
            update(try await answer(plan, q, words, limit, home: homeKeys, far: farKeys, complete: false))
            let got = await fetch(missing)
            try Task.checkCancellation()
            fetched += got
            if got < missing.count { complete = false }
        }
        if plan.searchesHome {
            let all = plan.homeKeys(keys(near: plan.focus, km: Self.homeKm) + (plan.near.map { keys(near: $0.town.location, km: min($0.town.radiusKm, Self.townKm)) } ?? []))
            // With the area not on the phone yet, the few closest shards first: they usually have the answer, and what was named is not
            // looked for farther away once it is found. An area that is on the phone is always searched whole.
            let close = plan.homeKeys(keys(near: plan.focus, km: Self.nearKm))
            homeKeys = close
            if plan.near == nil, q.bbox == nil, close.count < all.count, all.contains(where: { set?.cached($0) == nil }) {
                try await load(close)
                let found = try await answer(plan, q, words, limit, home: close, far: [], complete: complete, fetched: fetched)
                if isAnswered(found.results, q, words, limit) { return found }
            }
            homeKeys = all
            try await load(all)
        }
        var out = try await answer(plan, q, words, limit, home: homeKeys, far: farKeys, complete: complete, fetched: fetched)
        // nothing at all around the user: look farther out before giving up
        if out.results.allSatisfy(Self.isLandmark), plan.searchesHome, !plan.homeInstalled, words.words.joined().count >= 4 || q.category != nil {
            homeKeys = keys(near: plan.focus, km: Self.wideKm)
            try await load(homeKeys)
            out = try await answer(plan, q, words, limit, home: homeKeys, far: farKeys, complete: complete, fetched: fetched)
        }
        // 2. around the town the text names; its outskirts only when the centre does not have it
        if let far = plan.far, far.strong || far.isAddress || !out.results.prefix(3).contains(where: { SearchIndex.isComplete(name: $0.name, words) }) {
            if !plan.farInstalled {
                farKeys = keys(near: far.town.location, km: min(far.town.radiusKm, Self.townKm))
                try await load(farKeys)
                let wide = keys(near: far.town.location, km: min(max(far.town.radiusKm, 15), Self.homeKm))
                if wide.count > farKeys.count, !(try await onQueue({ try self.farResults(far, q, words, limit, self.index(farKeys)).answered })) {
                    try await load(wide)
                    farKeys = wide
                }
            }
            out = try await answer(plan, q, words, limit, home: homeKeys, far: farKeys, complete: complete, fetched: fetched, useFar: true)
            if out.results.allSatisfy(Self.isLandmark) || (!complete && !plan.searchesHome && !plan.farInstalled && out.results.allSatisfy { $0.kind == .place || Self.isLandmark($0) }) {
                // that place's data cannot be had: what is around the user is better than nothing
                let near = try await onQueue { try self.homeIndex(plan, self.keys(near: plan.focus, km: Self.homeKm)).search(q).results }
                let have = Set(out.results.map(\.id))
                out.results = Array((out.results + near.filter { !have.contains($0.id) }).prefix(limit))
            }
        }
        return out
    }

    /// Whether shards farther out could only add places farther away: the door, enough of the category, or enough places of that name.
    private func isAnswered(_ r: [SearchResult], _ q: SearchQuery, _ words: SearchIndex.QueryWords, _ limit: Int) -> Bool {
        let near = r.filter { ($0.distanceM ?? .infinity) <= Self.nearKm * 1000 }
        if let first = words.words.first, words.words.count > 1, let n = SearchIndex.houseNumber(first) {
            return near.first.map { $0.kind == .address && SearchIndex.houseNumber(SearchIndex.tokens($0.name).first ?? "") == n } ?? false
        }
        if near.count >= limit, near.allSatisfy({ $0.category != nil }) { return true }
        return near.filter { SearchIndex.isComplete(name: $0.name, words) }.count >= (words.words.count > 1 ? 1 : max(limit / 2, 1))
    }

    /// Parks within `withinM` metres of a point, nearest first (`SearchIndex.parks`), from the installed region or the shards
    /// around it, fetched as needed. Nil: no search data for there could be had, which is not the same as no parks.
    public func parks(near c: Coordinate, withinM: Double, limit: Int = 12) async throws -> [SearchResult]? {
        let i = try await index(around: [c], km: withinM / 1000)
        return i.parts.isEmpty ? nil : try i.parks(near: c, withinM: withinM, limit: limit)
    }

    /// The address at a point (a dropped pin, the current location): the nearest door within `withinM` metres, or nil.
    public func address(at c: Coordinate, withinM: Double = 150) async throws -> SearchResult? {
        let i = try await index(around: [c], km: withinM / 1000 + 0.05, maxShards: 8)
        return try i.nearestAddress(to: c, withinM: withinM)
    }

    /// An index over the shards around some points (a route, a trip's towns), fetched as needed, nearest to the first points first and at most
    /// `maxShards`; or the installed region's when every point is in it. It has file handles of its own: use it on any one queue.
    public func index(around points: [Coordinate], km: Double, maxShards: Int = 40) async throws -> SearchIndex {
        if let path = await onQueue({ () -> String? in
            guard let i = self.installed, !points.isEmpty, points.allSatisfy({ self.isInstalled($0) }) else { return nil }
            return i.parts.first?.path
        }) { return try SearchIndex(path: path) }
        guard let set, await manifestReady(waiting: {}) else { return SearchIndex(parts: []) }
        var seen = Set<ShardSet.Ref>(), keys: [ShardSet.Ref] = []
        for p in points where keys.count < maxShards {
            for k in set.keys(lat: p.lat, lon: p.lon, km: km) where keys.count < maxShards && seen.insert(k).inserted { keys.append(k) }
        }
        _ = await fetch(keys.filter { set.cached($0) == nil })
        return SearchIndex(parts: keys.compactMap { k in set.cached(k).flatMap { try? SearchPart(path: $0.path) } })
    }

    /// Places named in `texts` ("costco austin", "seattle"), as points to give to `index(around:)`.
    public func places(in texts: [String], focus: Coordinate?) -> [Coordinate] {
        texts.compactMap { t in
            guard StopCategories.resolve(t) == nil, let p = gazetteer?.parse(SearchIndex.queryWords(SearchIndex.cleanText(t, states: [])).words.map(SearchIndex.strip), focus: focus) else { return nil }
            return (p.reading?.town ?? p.whole.first { $0.size >= Gazetteer.wellKnown || p.exactly })?.location
        }
    }

    /// The town a whole spoken or typed name means: "memphis", "cleveland ohio", "78701". Nil for anything else, and for a village named
    /// without its state that too few people know to mean it over something near them. A state is not a place to drive to.
    public func town(named text: String, focus: Coordinate?) -> Gazetteer.Town? {
        guard StopCategories.resolve(text) == nil, let gazetteer else { return nil }
        let words = SearchIndex.queryWords(SearchIndex.cleanText(text, states: [])).words.map(SearchIndex.strip)
        guard !words.isEmpty else { return nil }
        let (whole, exactly, _) = gazetteer.parse(words, focus: focus)
        return whole.first { t in
            t.kind != .state && (exactly || ([.city, .town, .village].contains(t.kind) && t.size >= Gazetteer.wellKnown))
        }
    }

    // MARK: plan (on the queue)

    struct Plan {
        var focus: Coordinate?
        /// The towns the whole text names, and those it is the start of.
        var whole: [Gazetteer.Town] = [], isTown = false, typed: [Gazetteer.Town] = []
        /// The town meant if the text is one with a typing error; shown when nothing has the name as typed.
        var misspelled: Gazetteer.Town?
        /// A place named at the end of the text: in the user's own area, or elsewhere.
        var near: Gazetteer.Reading?, far: Gazetteer.Reading?
        var homeInstalled = false, farInstalled = false
        var searchesHome: Bool { (focus != nil || homeInstalled) && !isTown && !(far?.strong ?? false) }
        var onlyInstalled: Bool { (homeInstalled || !searchesHome) && (far == nil || farInstalled) }
        func homeKeys(_ k: [ShardSet.Ref]) -> [ShardSet.Ref] {
            var seen = Set<ShardSet.Ref>()
            return homeInstalled ? [] : k.filter { seen.insert($0).inserted }
        }
    }

    private func plan(_ q: SearchQuery, _ words: SearchIndex.QueryWords) -> Plan {
        var p = Plan(focus: q.focus)
        p.homeInstalled = q.focus.map(isInstalled) ?? (installed != nil)
        guard q.category == nil, q.bbox == nil, q.readings ?? true, let gazetteer else { return p }
        let ws = words.words.map(SearchIndex.strip)
        let (whole, exactly, reading) = gazetteer.parse(ws, focus: q.focus)
        p.whole = whole
        p.isTown = exactly && !(q.kinds.map { !$0.isEmpty && !$0.contains(.place) } ?? false)
        if q.kinds.map({ !$0.isEmpty && !$0.contains(.place) }) ?? false { p.whole = [] }
        else if whole.isEmpty, words.prefixLast, ws.joined().count >= 3, SearchIndex.houseNumber(ws[0]) == nil, StopCategories.resolve(q.text) == nil {
            p.typed = gazetteer.starting(ws, limit: 2).filter { $0.size >= 2000 }
        }
        if whole.isEmpty, p.typed.isEmpty, reading == nil, ws.count <= 4, StopCategories.resolve(q.text) == nil, q.kinds.map({ $0.isEmpty || $0.contains(.place) }) ?? true {
            let code = ws.count > 1 ? SearchIndex.stateCodes.values.first { $0 == ws.last } : nil
            p.misspelled = gazetteer.misspelled(code == nil ? ws : Array(ws.dropLast()), state: code?.uppercased(), focus: q.focus).first
        }
        guard let r = reading else { return p }
        let here = q.focus.map { SearchIndex.haversine($0, r.town.location) <= Self.sameAreaM } ?? false
        let townInstalled = installed.map { SearchIndex.stateCodes[$0.region]?.uppercased() == r.town.state } ?? false
        if here || (p.homeInstalled && townInstalled) { p.near = r } else { p.far = r; p.farInstalled = townInstalled }
        return p
    }

    private func isInstalled(_ c: Coordinate) -> Bool {
        guard let region = installed?.region, let code = SearchIndex.stateCodes[region]?.uppercased() else { return installed != nil && archive == nil }
        if let s = stateNear, SearchIndex.haversine(s.at, c) < 2000 { return s.state == code }
        let s = gazetteer?.nearest(to: c)?.state
        stateNear = (c, s)
        return s == code
    }

    // MARK: answers (on the queue)

    private func homeIndex(_ p: Plan, _ keys: [ShardSet.Ref]) -> SearchIndex { p.homeInstalled ? installed ?? SearchIndex(parts: []) : index(keys) }

    /// The index over those of `keys` that are on the phone.
    private func index(_ keys: [ShardSet.Ref]) -> SearchIndex {
        clock += 1
        let parts = keys.compactMap { k -> SearchPart? in
            if let o = open[k] { open[k] = (o.part, clock); return o.part }
            guard let u = set?.cached(k), let part = try? SearchPart(path: u.path) else { return nil }
            open[k] = (part, clock)
            return part
        }
        if open.count > Self.openLimit {
            for (k, _) in open.filter({ $0.value.used < clock }).sorted(by: { $0.value.used < $1.value.used }).prefix(open.count - Self.openLimit) { open[k] = nil }
        }
        return SearchIndex(parts: parts)
    }

    private func answer(_ p: Plan, _ q: SearchQuery, _ words: SearchIndex.QueryWords, _ limit: Int, home: [ShardSet.Ref], far: [ShardSet.Ref],
                        complete: Bool, fetched: Int = 0, useFar: Bool? = nil) async throws -> Answer {
        try await onQueue { [self] in
            let homeIndex = p.searchesHome ? homeIndex(p, home) : SearchIndex(parts: [])
            var out = homeIndex.parts.isEmpty ? [] : try homeIndex.search(q).results
            // "326 livingston st brooklyn": some address rows have no town, so the words can match only doors in the next one. The named town decides.
            if let n = p.near, n.isAddress, !homeIndex.parts.isEmpty, !(out.first.map { isDoor($0, n) } ?? false) {
                let there = try farResults(n, q, words, limit, homeIndex)
                if there.answered { let have = Set(there.results.map(\.id)); out = there.results + out.filter { !have.contains($0.id) } }
            }
            var shards = p.homeInstalled ? 0 : homeIndex.parts.count
            if let f = p.far, useFar ?? (f.strong || !far.isEmpty) {
                let i = p.farInstalled ? installed ?? SearchIndex(parts: []) : index(far)
                shards += p.farInstalled ? 0 : i.parts.count
                let there = try farResults(f, q, words, limit, i)
                let have = Set(there.results.map(\.id))
                let here = out.filter { !have.contains($0.id) }
                let town = place(f.town, q.focus)
                // the place itself is on the list too, so the map can go there; right after the matches, or first when there are none
                if f.strong || f.isAddress || there.answered { out = Array(there.results.prefix(max(limit - 1, 1))) + [town] + here }
                else { out = here + there.results + [town] }
            }
            // well-known places that are on the phone, with or without a connection
            if usesLandmarks(q), let table = landmarks?.now {
                out = Landmarks.merge(table.matches(words, focus: q.focus, bbox: q.bbox), into: out, words: words)
                if let f = q.focus, q.bbox == nil, StopCategories.asksForAirports(q.text) {
                    out = Landmarks.lead(table.airports(near: f), into: out, filedWithin: 3000)
                }
            }
            if let f = q.focus, asksForMalls(q), let table = landmarks?.now { out = Landmarks.lead(table.malls(near: f), into: out) }
            // the text is the name of a city: the city first, unless it is a small far one that shares its name with something here
            func isListed(_ t: Gazetteer.Town) -> Bool {
                out.contains { $0.kind == .place && SearchIndex.haversine($0.location, t.location) < max(10_000, t.radiusKm * 1000)
                    && SearchIndex.tokens($0.name) == SearchIndex.tokens(t.name) }
            }
            var lead: [SearchResult] = [], last: [SearchResult] = []
            for (n, t) in p.whole.prefix(3).enumerated() where !isListed(t) {
                let near = q.focus.map { SearchIndex.haversine($0, t.location) < 60_000 } ?? false
                let clear = t.kind == .zip || t.kind == .state || near || t.size >= Gazetteer.wellKnown || !out.contains { SearchIndex.isComplete(name: $0.name, words) }
                if n == 0 && clear { lead.append(place(t, q.focus)) } else if t.size >= 500 { last.append(place(t, q.focus)) }
            }
            if let t = p.misspelled, !isListed(t), !out.contains(where: { SearchIndex.isComplete(name: $0.name, words) }) { lead.append(place(t, q.focus)) }
            for t in p.typed.prefix(1) where !isListed(t) { last.append(place(t, q.focus)) }
            // one door can be in the data twice (two sources, or two map objects)
            var doors: [SearchResult] = []
            out = out.filter { r in
                guard r.kind == .address else { return true }
                if doors.contains(where: { Self.door($0.name) == Self.door(r.name) && SearchIndex.haversine($0.location, r.location) < 100 }) { return false }
                doors.append(r)
                return true
            }
            let room = max(limit - lead.count - last.count, 1)
            return Answer(results: Array((lead + out.prefix(room) + last).prefix(limit)), isComplete: complete, shards: shards, fetched: fetched,
                          isLayerMissing: !complete && lock.withLock { layerMissing })
        }
    }

    /// A door's name with its street words written out: "577 5th Ave" is "577 5th Avenue".
    private static func door(_ name: String) -> [String] { SearchIndex.tokens(name).map { SearchIndex.abbreviations[$0]?.first ?? $0 } }

    /// A door with the number asked for, in the named town or just outside it.
    private func isDoor(_ r: SearchResult, _ f: Gazetteer.Reading) -> Bool {
        r.kind == .address && SearchIndex.houseNumber(SearchIndex.tokens(r.name).first ?? "") == SearchIndex.houseNumber(f.what[0])
            && SearchIndex.haversine(r.location, f.town.location) <= max(15_000, f.town.radiusKm * 1500)
    }

    /// The search around a town elsewhere, as if the user were there. `answered`: it holds what was asked for, not only something like it.
    private func farResults(_ f: Gazetteer.Reading, _ q: SearchQuery, _ words: SearchIndex.QueryWords, _ limit: Int, _ index: SearchIndex) throws -> (results: [SearchResult], answered: Bool) {
        guard !index.parts.isEmpty else { return ([], false) }
        let centre = f.town.location, what = SearchIndex.QueryWords(words: f.what, prefixLast: false), text = f.what.joined(separator: " ")
        func moved(_ r: [SearchResult]) -> [SearchResult] {
            r.map { var r = $0; r.distanceM = q.focus.map { SearchIndex.haversine($0, r.location) }; return r }
        }
        if let cat = StopCategories.resolve(text) {
            let r = try index.search(SearchQuery(text: "", focus: centre, kinds: q.kinds, limit: limit, category: cat.id)).results
                .filter { $0.category == cat.id && ($0.distanceM ?? 0) <= Self.sameAreaM }
            if !r.isEmpty { return (moved(r), true) }
        }
        func isIt(_ r: SearchResult) -> Bool {
            if f.isAddress { return isDoor(r, f) }
            return SearchIndex.isComplete(name: r.name, what) || SearchIndex.isComplete(name: r.name, words)
        }
        var there = q
        there.focus = centre
        let all = try index.search(there).results
        if all.first.map(isIt) ?? false { return (moved(all), true) }
        // the words before the town alone: the index may file the place under another town, or under none
        there.text = text + " "
        let have = Set(all.map(\.id))
        let more = try index.search(there).results.filter { !have.contains($0.id) }
        let good = (all + more).filter(isIt), ids = Set(good.map(\.id))
        return (moved(Array((good + (all + more).filter { !ids.contains($0.id) }).prefix(limit))), !good.isEmpty)
    }

    /// "mall", not in a town or a box.
    private func asksForMalls(_ q: SearchQuery) -> Bool {
        q.bbox == nil && (q.category ?? StopCategories.resolve(q.text)?.id) == "mall" && (q.kinds.map { $0.isEmpty || $0.contains(.poi) } ?? true)
    }

    /// A typed name, not a category, asked of places of every kind or of points of interest.
    private func usesLandmarks(_ q: SearchQuery) -> Bool {
        q.category == nil && StopCategories.resolve(q.text) == nil && (q.kinds.map { $0.isEmpty || $0.contains(.poi) } ?? true)
    }

    private static func isLandmark(_ r: SearchResult) -> Bool { r.id & Landmarks.idBit != 0 && r.id & townID == 0 }

    /// Ids of gazetteer places, above those of every index row (`SearchIndex` uses bit 50 for address points).
    static let townID = 1 << 60

    private func place(_ t: Gazetteer.Town, _ focus: Coordinate?) -> SearchResult {
        let state = SearchIndex.stateCodes.first { $0.value.uppercased() == t.state }?.key.split(separator: "-").map { $0 == "of" ? "of" : $0.capitalized }.joined(separator: " ") ?? t.state
        var r = SearchResult(id: Self.townID | t.id, kind: .place, name: t.name, context: t.kind == .state ? "State" : state, location: t.location,
                             distanceM: focus.map { SearchIndex.haversine($0, t.location) }, score: 1, osm: "g\(t.id)")
        r.rank = 95
        return r
    }

    // MARK: shards

    private func keys(near c: Coordinate?, km: Double) -> [ShardSet.Ref] { c.flatMap { set?.keys(lat: $0.lat, lon: $0.lon, km: km) } ?? [] }

    /// Reads the manifest if it is not known yet; a failure is not tried again for 30 s, so typing offline does not wait for it.
    private func manifestReady(waiting: () async -> Void) async -> Bool {
        guard let set else { return false }
        if set.isReady { return true }
        guard lock.withLock({ Date().timeIntervalSince(manifestFailed) > 30 }) else { return false }
        if !set.manifestIsCached { await waiting() }
        do { try await set.load() } catch {
            if !(error is CancellationError) { lock.withLock { manifestFailed = Date(); layerMissing = !(error is URLError) } }
            return false
        }
        lock.withLock { layerMissing = false }
        return true
    }

    /// How many of `keys` arrived.
    private func fetch(_ keys: [ShardSet.Ref]) async -> Int {
        guard let set, !keys.isEmpty else { return 0 }
        return await withTaskGroup(of: Bool.self) { group in
            var next = keys.makeIterator(), n = 0
            for _ in 0..<Self.parallel { if let k = next.next() { group.addTask { (try? await set.file(k)) != nil } } }
            while let ok = await group.next() {
                if ok { n += 1 }
                if let k = next.next() { group.addTask { (try? await set.file(k)) != nil } }
            }
            return n
        }
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try work() }) } }
    }
    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }
}
