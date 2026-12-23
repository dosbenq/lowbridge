import Foundation

/// NAV-23: the month's tile requests, counted across launches (a number and a month, no tile data, nothing from TomTom). The free tier is
/// 200,000 tile requests a month for the key; this counts what this app sent. The map layer stops at 85% of it, rerouting at 95%, so the
/// rest of the month keeps working routes at typical speeds instead of a quota error. Other apps or devices on the same key are not seen.
public final class TrafficQuota: @unchecked Sendable {
    public static let monthly = 200_000, mapStop = 0.85, allStop = 0.95
    private let lock = NSLock()
    private var month = "", count = 0
    private let load: () -> (month: String, count: Int)?, save: (String, Int) -> Void

    public init(load: @escaping () -> (month: String, count: Int)?, save: @escaping (String, Int) -> Void) {
        self.load = load; self.save = save
        if let s = load() { month = s.month; count = s.count }
    }

    /// Persisted in UserDefaults (a month label and a count).
    public static func persistent(_ d: UserDefaults = .standard) -> TrafficQuota {
        TrafficQuota(load: { d.string(forKey: "trafficQuotaMonth").map { ($0, d.integer(forKey: "trafficQuotaCount")) } },
                     save: { d.set($0, forKey: "trafficQuotaMonth"); d.set($1, forKey: "trafficQuotaCount") })
    }

    static func label(_ now: Double) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let p = c.dateComponents([.year, .month], from: Date(timeIntervalSince1970: now))
        return String(format: "%04d-%02d", p.year!, p.month!)
    }

    public func used(now: Double) -> Int { lock.withLock { roll(now); return count } }
    private func roll(_ now: Double) { let m = Self.label(now); if m != month { month = m; count = 0 } }

    /// May `n` more requests go out? The map stops earlier than everything else.
    public func allows(_ n: Int, map: Bool, now: Double) -> Bool {
        lock.withLock { roll(now); return Double(count + n) <= Double(Self.monthly) * (map ? Self.mapStop : Self.allStop) }
    }
    public func add(_ n: Int, now: Double) { lock.withLock { roll(now); count += n; save(month, count) } }
}
