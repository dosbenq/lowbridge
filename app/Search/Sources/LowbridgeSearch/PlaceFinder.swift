import Foundation
import LowbridgeRegions

/// Search anywhere in the US: the one entry point for the app (docs/interfaces/search.md, "Shards"). It works out which shards a query needs,
/// fetches those that are not on the phone, and ranks everything with `SearchIndex`, the same code as for a whole region.
///
/// Its sources, any of which may be missing: an installed region's index file (used where the user is in that region, so nothing is
/// fetched there), the shards of the published US set, the address layers, and the bundled `Gazetteer`. Thread-safe; results come back on no particular thread.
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
        /// Whether the town named in the text has what was asked for.
        var farAnswered = false
    }

    public static let homeKm = 25.0
    static let nearKm = 8.0, wideKm = 60.0, townKm = 6.0, sameAreaM = 40_000.0, parallel = 6, openLimit = 96
    /// How many shards each step of a search fetches, nearest first.
    static let steps = [1, 1, 2, 4, 8]

    public let archive: ShardArchive?, addresses: AddressLayers?
    private let set: ShardSet?
    private let gazetteer: Gazetteer?
    private let queue = DispatchQueue(label: "app.lowbridge.search.us", qos: .userInitiated)
    // on `queue`
    private var open: [ShardSet.Ref: (part: SearchPart, used: Int)] = [:]
    private var clock = 0
    private var installed: SearchIndex?
    private var stateNear: (at: Coordinate, state: String?)?
    // under `lock`
    private let lock = NSLock()
    private var manifestFailed = Date.distantPast, layerMissing = false

    /// `addresses`: more house numbers, one file per source; nil to search without them.
    public init(archive: ShardArchive?, addresses: AddressLayers? = nil, gazetteer: Gazetteer? = .bundled) {
        self.archive = archive; self.addresses = addresses; self.gazetteer = gazetteer
        set = archive.map { ShardSet(base: $0, layers: addresses) }
    }

    /// The installed region's index file, or nil when there is none or it is about to be replaced. Returns once no search uses the old one.
    public func setInstalled(path: String?) async {
        await onQueue { self.installed = path.flatMap { try? SearchIndex(path: $0) } }
    }

    /// Where the shards are kept on this device.
    public var cacheDirectory: URL? { archive?.cacheDirectory }

    // MARK: search

    /// `update` gets what the data already on the phone gives, and what each step of fetching adds; the returned answer is the final one.
    /// `q.focus` is the user's location or the map centre: results are around it unless the text names another place.
    ///
    /// Shards are fetched nearest first, a few at a time, and only until the answer cannot change by going farther out: what was asked for
    /// has been found closer than the nearest shard not read yet (NAV-4b.md, "Bytes"). What is on the phone already is always used.
    public func search(_ q: SearchQuery, update: @Sendable (Answer) -> Void = { _ in }) async throws -> Answer {
        let words = SearchIndex.queryWords(SearchIndex.cleanText(q.text, states: []))
        guard q.category != nil || !words.words.isEmpty else { return Answer(results: [], isComplete: true) }
        let limit = q.limit ?? 10, isStreet = q.category == nil && words.words.count > 1 && SearchIndex.houseNumber(SearchIndex.strip(words.words[0])) != nil
        let plan = await onQueue { self.plan(q, words) }
        let ready = await manifestReady { if let a = try? await self.answer(plan, q, words, limit, home: [], far: [], complete: false) { update(a) } }
        var fetched = 0, complete = ready || plan.onlyInstalled, homeKeys: [ShardSet.Ref] = [], farKeys: [ShardSet.Ref] = []

        /// Reads `pieces` from the nearest outwards until `settled`, which gets the answer so far and how far away the nearest unread piece is.
        func outwards(_ pieces: [ShardSet.Piece], far: Bool, settled: (Answer, Double) -> Bool) async throws -> Answer {
            var missing = pieces.filter { set?.cached($0.ref) == nil }, step = 0
            while true {
                let left = Set(missing.map(\.ref)), have = pieces.map(\.ref).filter { !left.contains($0) }
                if far { farKeys = have } else { homeKeys = have }
                let a = try await answer(plan, q, words, limit, home: homeKeys, far: farKeys, complete: complete, fetched: fetched, useFar: far ? true : nil)
                guard let edge = missing.first?.km, have.isEmpty || !settled(a, edge) else { return a }
                var part = a
                part.isComplete = false
                update(part)
                let batch = missing.prefix(Self.steps[min(step, Self.steps.count - 1)]).map(\.ref)
                let got = await fetch(batch)
                try Task.checkCancellation()
                fetched += got
                step += 1
                missing.removeFirst(batch.count)
                if got < batch.count { complete = false }
                if got == 0 { missing = [] }   // no connection: do not wait for every other piece to fail too
            }
        }
        func inside(_ r: SearchResult, _ c: Coordinate?, _ km: Double) -> Bool { c.map { SearchIndex.haversine($0, r.location) <= km * 1000 } ?? false }
        /// Enough of what was asked for within `km` of `c`, so that nothing farther out belongs before it.
        func found(_ r: [SearchResult], _ what: SearchIndex.QueryWords, around c: Coordinate?, within km: Double) -> Bool {
            let near = r.filter { inside($0, c, km) }
            if near.filter({ $0.category != nil }).count >= min(limit, 5) { return true }
            let named = near.filter { SearchIndex.isComplete(name: $0.name, what) || SearchIndex.isComplete(name: $0.name, words) }
            // one place of that name will do, but of a chain, or for a single word, a few
            return named.count >= (what.words.count > 1 && !named.contains { $0.poi?.brand != nil } ? 1 : 3)
        }
        /// Not what was typed to the letter, but close enough not to read a whole city for something better: the street without that house
        /// number, or a name that starts with the same word.
        func nearlyFound(_ r: [SearchResult], _ what: SearchIndex.QueryWords) -> Bool {
            let w = what.words.map(SearchIndex.strip)
            guard let first = r.first(where: { $0.kind != .place }), !w.isEmpty else { return false }
            let name = SearchIndex.tokens(first.name)
            if isStreet { return first.kind == .street && SearchIndex.isComplete(name: first.name, SearchIndex.QueryWords(words: Array(w.dropFirst()), prefixLast: what.prefixLast)) }
            return first.kind == .poi && name.first.map { $0.count >= 4 && $0 == w[0] } ?? false
        }
        func homeIsSettled(_ a: Answer, _ edge: Double) -> Bool {
            if q.bbox != nil { return false }
            if edge >= Self.nearKm, nearlyFound(a.results, plan.near.map { SearchIndex.QueryWords(words: $0.what, prefixLast: false) } ?? words) { return true }
            if let n = plan.near, n.isAddress { return a.results.first.map { isDoor($0, n) } ?? false }
            if isStreet {
                return a.results.first.map { $0.kind == .address && inside($0, q.focus, edge)
                    && SearchIndex.houseNumber(SearchIndex.tokens($0.name).first ?? "") == SearchIndex.houseNumber(SearchIndex.strip(words.words[0])) } ?? false
            }
            if edge > 0, let t = plan.whole.first, t.size >= Gazetteer.wellKnown { return true }   // the text is a city: it is on the list already
            let what = plan.near.map { SearchIndex.QueryWords(words: $0.what, prefixLast: false) } ?? words
            if found(a.results, what, around: q.focus, within: edge) { return true }
            if let n = plan.near, a.results.first?.category != nil, found(a.results, what, around: n.town.location, within: edge) { return true }
            // a word still being typed: a full list from nearby will do until the next letter
            return edge >= Self.nearKm && words.prefixLast && a.results.count >= limit
        }
        let farWhat = plan.far.map { SearchIndex.QueryWords(words: $0.what, prefixLast: false) }
        func farIsSettled(_ a: Answer, _ edge: Double) -> Bool {
            guard let f = plan.far, let what = farWhat else { return false }
            guard a.farAnswered else { return edge >= Self.nearKm && nearlyFound(a.results, what) }
            return f.isAddress || edge >= min(f.town.radiusKm, Self.townKm) || found(a.results, what, around: f.town.location, within: edge)
        }

        let home = plan.searchesHome && !plan.homeInstalled ? pieces(around: [q.focus, plan.near?.town.location], km: Self.homeKm, addresses: isStreet) : []
        // the text means somewhere else: a state or ZIP, a house number or a kind of place with a town after it. Then that comes first.
        let isElsewhere = plan.far.map { $0.strong || $0.isAddress || StopCategories.resolve($0.what.joined(separator: " ")) != nil } ?? false
        var out = Answer(results: [], isComplete: complete)
        if !isElsewhere {
            // a name that may be of a place in another town: only the closest shard here, before looking there
            out = try await outwards(home, far: false) { a, edge in homeIsSettled(a, edge) || (plan.far != nil && edge > 0) }
        }
        if let far = plan.far, isElsewhere || !out.results.prefix(3).contains(where: { SearchIndex.isComplete(name: $0.name, words) }) {
            let there = plan.farInstalled ? [] : pieces(around: [far.town.location], km: min(max(far.town.radiusKm, 15), Self.homeKm), addresses: isStreet)
            out = try await outwards(there, far: true, settled: farIsSettled)
            if !out.farAnswered, plan.searchesHome, !nearlyFound(out.results, farWhat ?? words) {   // not there: around the user after all
                _ = try await outwards(home, far: false, settled: homeIsSettled)
                out = try await answer(plan, q, words, limit, home: homeKeys, far: farKeys, complete: complete, fetched: fetched, useFar: true)
            }
            if out.results.isEmpty || (!complete && !plan.searchesHome && !plan.farInstalled && out.results.allSatisfy { $0.kind == .place }) {
                // that place's data cannot be had: what is around the user is better than nothing
                let here = pieces(around: [q.focus], km: Self.homeKm, addresses: isStreet).map(\.ref)
                let near = try await onQueue { try self.homeIndex(plan, here).search(q).results }
                out.results = Array((out.results + near).prefix(limit))
            }
        } else if out.results.isEmpty, !home.isEmpty, words.words.joined().count >= 4 || q.category != nil {
            // nothing at all around the user: look farther out before giving up
            out = try await outwards(pieces(around: [q.focus], km: Self.wideKm, addresses: isStreet), far: false, settled: homeIsSettled)
        }
        return out
    }

    /// The address at a point (a dropped pin, the current location): the nearest door within `withinM` metres, or nil.
    public func address(at c: Coordinate, withinM: Double = 150) async throws -> SearchResult? {
        let i = try await index(around: [c], km: withinM / 1000 + 0.05, maxShards: 8)
        return try i.nearestAddress(to: c, withinM: withinM)
    }

    /// An index over the shards around some points (a route, a trip's towns), fetched as needed, nearest to the first points first and at most
    /// `maxShards`; `addresses` false leaves out the address layers, which hold no places; or the installed region's when every point is in it. It has file handles of its own: use it on any one queue.
    public func index(around points: [Coordinate], km: Double, maxShards: Int = 40, addresses: Bool = true) async throws -> SearchIndex {
        if let path = await onQueue({ () -> String? in
            guard let i = self.installed, !points.isEmpty, points.allSatisfy({ self.isInstalled($0) }) else { return nil }
            return i.parts.first?.path
        }) { return try SearchIndex(path: path) }
        guard let set, await manifestReady(waiting: {}) else { return SearchIndex(parts: []) }
        var seen = Set<ShardSet.Ref>(), keys: [ShardSet.Ref] = []
        for p in points where keys.count < maxShards {
            for k in set.near(lat: p.lat, lon: p.lon, km: km, addresses: addresses).map(\.ref) where keys.count < maxShards && seen.insert(k).inserted { keys.append(k) }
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
            var shards = p.homeInstalled ? 0 : homeIndex.parts.count, farAnswered = false
            if let f = p.far, useFar ?? (f.strong || !far.isEmpty) {
                let i = p.farInstalled ? installed ?? SearchIndex(parts: []) : index(far)
                shards += p.farInstalled ? 0 : i.parts.count
                let there = try farResults(f, q, words, limit, i)
                farAnswered = there.answered
                let have = Set(there.results.map(\.id))
                let here = out.filter { !have.contains($0.id) }
                let town = place(f.town, q.focus)
                // the place itself is on the list too, so the map can go there; right after the matches, or first when there are none
                if f.strong || f.isAddress || there.answered { out = Array(there.results.prefix(max(limit - 1, 1))) + [town] + here }
                else { out = here + there.results + [town] }
            }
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
                          isLayerMissing: !complete && lock.withLock { layerMissing }, farAnswered: farAnswered)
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

    /// The shards within `km` of any of the points, nearest to one of them first.
    private func pieces(around points: [Coordinate?], km: Double, addresses: Bool) -> [ShardSet.Piece] {
        guard let set else { return [] }
        var best: [ShardSet.Ref: Double] = [:], order: [ShardSet.Ref] = []
        for c in points.compactMap({ $0 }) {
            for p in set.near(lat: c.lat, lon: c.lon, km: km, addresses: addresses) {
                if let b = best[p.ref] { best[p.ref] = min(b, p.km) } else { best[p.ref] = p.km; order.append(p.ref) }
            }
        }
        return order.enumerated().sorted { (best[$0.element]!, $0.offset) < (best[$1.element]!, $1.offset) }.map { ShardSet.Piece(ref: $0.element, km: best[$0.element]!) }
    }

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
        let (n, refused) = await withTaskGroup(of: Error?.self) { group in
            var next = keys.makeIterator(), n = 0, refused = false
            func add() { if let k = next.next() { group.addTask { do { _ = try await set.file(k); return nil } catch { return error } } } }
            for _ in 0..<Self.parallel { add() }
            while let e = await group.next() {
                if let e { if !(e is URLError || e is CancellationError) { refused = true } } else { n += 1 }
                add()
            }
            return (n, refused)
        }
        lock.withLock { if n > 0 { layerMissing = false } else if refused { layerMissing = true } }   // the server is there, the data is not
        return n
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try work() }) } }
    }
    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }
}
