import Foundation
import LowbridgeEngine

/// Live traffic for a route (LB-199, docs/interfaces/traffic.md): flow tiles for the first 40 min of the route, matched to edges
/// by the engine, handed back as a `TrafficOverlay` for the next route request. No network code here: `transport` fetches one tile
/// (the app's URLSession, a stub in tests) and returns its decoded bytes and Cache-Control header.
///
/// TomTom terms: tiles are cached in memory, on this device only, for no longer than their Cache-Control max-age (no header, or
/// no-store / no-cache: not cached), then dropped; nothing is written to disk and nothing is kept as history. Without a key nothing
/// is requested; any failure (no network, a bad key, quota) gives nil, and the route stays on typical speeds.
public actor LiveTraffic {
    public typealias Transport = @Sendable (TileID, String) async throws -> (data: Data, cacheControl: String?)
    public static let horizon_s = 2400.0, margin_m = 1000.0, maxTiles = 40, parallel = 4
    /// Rerouting takes a cached tile only if it was fetched less than this long ago, so the overlay built from it still has at least
    /// 52 s of its 60 s max-age left when the next refresh (every 50 s) arrives: the data never lapses between refreshes (NAV-23b).
    public static let reuse_s = 8.0

    struct Entry { var data: Data; var fetched: Double; var expires: Double }
    private var cache: [TileID: Entry] = [:]
    private let transport: Transport
    private let clock: @Sendable () -> Double
    public private(set) var requests = 0  // tile requests sent (tests, budget logs)
    private let quota: TrafficQuota?  // NAV-23: the month's count of every request sent, kept across launches

    public init(transport: @escaping Transport, clock: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }, quota: TrafficQuota? = nil) {
        self.transport = transport; self.clock = clock; self.quota = quota
    }

    /// Seconds a response may be kept: Cache-Control max-age, 0 without one or with no-store / no-cache.
    public static func maxAge(_ cacheControl: String?) -> Double {
        guard let cc = cacheControl?.lowercased(), !cc.contains("no-store"), !cc.contains("no-cache"),
              let r = cc.range(of: #"max-age\s*=\s*\d+"#, options: .regularExpression) else { return 0 }
        return Double(cc[r].split(separator: "=").last!.trimmingCharacters(in: .whitespaces)) ?? 0
    }

    /// The overlay for `route` (computed at typical speeds), or nil: no key, nothing fetched, or nothing matched.
    /// `fetched` tiles and their age go into the overlay; the engine's matcher runs on the caller's task.
    /// `expires`: when the first of the tiles' max-age ends (seconds since 1970): past it the overlay may no longer be used (NAV-23b).
    public func overlay(for route: Route, engine: Engine, key: String?, from_m: Double = 0) async -> (overlay: TrafficOverlay, tiles: Int, expires: Double)? {
        guard let key, !key.isEmpty else { return nil }
        let ids = Array(Engine.corridorTiles(route: route, horizon_s: Self.horizon_s, margin_m: Self.margin_m, from_m: from_m).prefix(Self.maxTiles))
        let fetched = await fetch(ids, key: key, reuseWithin_s: Self.reuse_s).tiles
        let got = fetched.map { (id: $0.id, data: $0.data, fetched: $0.fetched) }
        let expires = fetched.map(\.expires).min() ?? 0
        guard !got.isEmpty, got.count == ids.count || got.count * 2 >= ids.count else { return nil }  // mostly failed: typical speeds
        let now = clock(), oldest = got.map(\.fetched).min() ?? now
        let observed = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: oldest))
        let (o, _) = engine.trafficOverlay(tiles: got.map { ($0.id, $0.data) }, age_s: max(0, (now - oldest).rounded()), observed_at: observed)
        guard !o.edges.isEmpty || !(o.closed ?? []).isEmpty else { return nil }
        return (o, got.count, expires)
    }

    /// Fetches the tiles not in the cache (at most `parallel` at a time); a failed tile is left out.
    func tiles(_ ids: [TileID], key: String) async -> [(id: TileID, data: Data, fetched: Double)] {
        await fetch(ids, key: key).tiles.map { ($0.id, $0.data, $0.fetched) }
    }

    /// `tiles`, and how many requests this call sent (cache hits are free). NAV-23: the map layer counts its own requests from this, as
    /// a difference of `requests` would also count the reroute loop's concurrent fetches.
    /// `reuseWithin_s`: a cached tile older than this (since it was fetched) is asked for again though its max-age has not ended, so that a
    /// refresh every 50 s always has data that outlives the next refresh (rerouting, NAV-23b); one the map layer fetched a few seconds ago is shared.
    /// `renew`: ask again even for a tile still in the cache (the map renews a tile just before its max-age ends, so the lines do not lapse).
    /// `expires` is when max-age ends (equal to `fetched` when the response may not be kept). `forMap`: the map layer is asking, which the
    /// monthly allowance stops earlier than rerouting; `blocked` says the allowance held a request back.
    func fetch(_ ids: [TileID], key: String, forMap: Bool = false, renew: Bool = false, reuseWithin_s: Double = .infinity) async
        -> (tiles: [(id: TileID, data: Data, fetched: Double, expires: Double)], sent: Int, blocked: Bool) {
        var sent = 0, blocked = false
        let now = clock()
        cache = cache.filter { $0.value.expires > now }  // past max-age: gone
        var out: [(id: TileID, data: Data, fetched: Double, expires: Double)] = []
        var todo: [TileID] = []
        for id in ids { if !renew, let e = cache[id], now - e.fetched < reuseWithin_s { out.append((id, e.data, e.fetched, e.expires)) } else { todo.append(id) } }
        let t = transport
        var i = 0
        while i < todo.count {
            let batch = todo[i..<min(i + Self.parallel, todo.count)]
            i += batch.count
            if let q = quota, !q.allows(batch.count, map: forMap, now: now) { blocked = true; break }
            quota?.add(batch.count, now: now)
            requests += batch.count; sent += batch.count
            let results = await withTaskGroup(of: (TileID, (Data, String?)?).self) { g in
                for id in batch { g.addTask { (id, try? await t(id, key)) } }
                var r: [(TileID, (Data, String?)?)] = []
                for await x in g { r.append(x) }
                return r
            }
            let at = clock()
            for (id, res) in results.sorted(by: { $0.0 < $1.0 }) {
                guard let (data, cc) = res else { continue }
                let age = Self.maxAge(cc)
                if age > 0 { cache[id] = Entry(data: data, fetched: at, expires: at + age) }
                out.append((id, data, at, at + age))
            }
        }
        return (out.sorted { $0.id < $1.id }, sent, blocked)
    }

    /// The cached tiles among `ids` that are still within max-age: no request (NAV-23: the map redraws from what rerouting just fetched).
    func cachedTiles(_ ids: [TileID]) -> [(id: TileID, data: Data, fetched: Double, expires: Double)] {
        let now = clock()
        return ids.compactMap { id in cache[id].flatMap { $0.expires > now ? (id, $0.data, $0.fetched, $0.expires) : nil } }
    }

    /// Drops every cached tile (key removed, live traffic turned off).
    public func clear() { cache = [:] }
    public var cachedTiles: Int { cache.count }
}

/// The traffic delay still ahead, for `ArrivalEstimator.traffic` (LB-053 hook). The route's maneuvers carry typical durations and
/// `route.traffic` says where the delay sits; given the remaining typical seconds, this finds the distance driven, then the delay
/// in the rest of the route, faded as the data ages (full up to 10 min, nothing at 30 min, the engine's rule).
public struct TrafficDelay {
    let total_s: Double, profile: [[Double]]
    let stepStart_s: [Double], stepStart_m: [Double], steps_s: [Double], steps_m: [Double]
    let typical_s: Double
    public let observedAt: Double  // seconds since 1970 when the speeds were observed, minus their age at request time
    /// NAV-23b: when the data's max-age ends; the delay is 0 from then on (typical speeds).
    public let expiresAt: Double

    /// nil when the route has no live-traffic delay.
    public init?(route: Route, requestedAt: Double, expiresAt: Double = .infinity) {
        guard let t = route.traffic, t.delay_s > 0, requestedAt < expiresAt else { return nil }
        self.expiresAt = expiresAt
        total_s = t.delay_s; profile = t.profile
        var s = 0.0, m = 0.0, ss: [Double] = [], sm: [Double] = []
        for x in route.maneuvers { ss.append(s); sm.append(m); s += x.duration_s; m += x.distance_m }
        stepStart_s = ss; stepStart_m = sm; steps_s = route.maneuvers.map(\.duration_s); steps_m = route.maneuvers.map(\.distance_m)
        typical_s = s
        observedAt = requestedAt - t.age_s
    }

    /// Delay (s) in the part of the route after the point with `remaining_s` typical seconds left, at data age `age_s`.
    public func ahead(remaining_s: Double, age_s: Double) -> Double {
        let done_s = min(max(typical_s - remaining_s, 0), typical_s)
        // Distance driven: interpolate inside the step that holds done_s.
        var k = 0
        while k + 1 < stepStart_s.count && stepStart_s[k + 1] <= done_s { k += 1 }
        let along = stepStart_m.isEmpty ? 0 : stepStart_m[k] + (steps_s[k] > 0 ? (done_s - stepStart_s[k]) / steps_s[k] : 0) * steps_m[k]
        // Delay accumulated up to there.
        var passed = 0.0
        for i in 1..<max(profile.count, 1) {
            let (m0, d0, m1, d1) = (profile[i - 1][0], profile[i - 1][1], profile[i][0], profile[i][1])
            if along >= m1 { passed = d1; continue }
            if along > m0 { passed = d0 + (d1 - d0) * (along - m0) / max(m1 - m0, 1e-9) }
            break
        }
        return max(total_s - passed, 0) * Engine.trafficFreshness(age_s: age_s)
    }

    /// The hook for `ArrivalEstimator.traffic`, reading the clock for the data's age.
    public func hook(now: @escaping () -> Double = { Date().timeIntervalSince1970 }) -> (Double) -> Double {
        { rem in now() >= self.expiresAt ? 0 : self.ahead(remaining_s: rem, age_s: now() - self.observedAt) }
    }
}
