import Foundation
import LowbridgeEngine

/// Reroute on live traffic and closures while driving (LB-200, NAV-2). Pure policy plus one comparison step; the app supplies the
/// engine, the flow tiles and the clock, so a replay test runs the whole decision with synthetic tiles and no network.
///
/// Every `refresh_s` (50 s: tiles live 60 s and the next ones must arrive before the last run out, NAV-23b) the app brings the flow tiles ahead up to date and calls `check`: the rest of the route being driven and the best
/// route from the car's place are costed under the same overlay, by the same engine. The new route is taken when it saves more than
/// `minSaving_s`, or when the route ahead uses a road the overlay closes and the new route does not. After a reroute nothing is
/// proposed for `cooldown_s`, so a jam that moves does not flip the route back and forth.
public struct TrafficRerouteConfig: Equatable {
    public var refresh_s = 50.0, minSaving_s = 120.0, cooldown_s = 300.0
    /// Only look at routes with at least this much left (a reroute near the end gains nothing).
    public var minRemaining_s = 300.0
    /// After a refresh that got no data, this many fresh refreshes in a row are needed before a saving (not a closure) can change the route:
    /// a flaky connection must not make the route flip back and forth.
    public var confirmAfterMiss = 2
    public init() {}
}

public enum TrafficRerouteDecision: Equatable {
    case stay
    /// Take `route`. `saving_s` is negative for a closure that forces a longer way round.
    case reroute(saving_s: Double, closure: Bool)

    /// What the voice says (one short sentence).
    public var prompt: String? {
        guard case .reroute(let s, let closure) = self else { return nil }
        let m = Int((abs(s) / 60).rounded())
        if closure { return s >= 0 && m >= 1 ? "A road ahead is closed. Taking a faster way, saving \(m) minutes." : "A road ahead is closed. Taking another route." }
        return "Traffic ahead. Taking a faster route, saving \(max(m, 1)) minutes."
    }
}

public struct TrafficRerouter {
    public var config: TrafficRerouteConfig
    public private(set) var lastCheck: Double?, lastReroute: Double?
    /// (time, flow tiles requested) per refresh, for the budget report.
    public private(set) var tileLog: [(t: Double, tiles: Int)] = []
    public private(set) var checks = 0, reroutes = 0, misses = 0
    private var streak = Int.max  // fresh refreshes in a row since the last miss (no miss yet: enough)
    public init(config: TrafficRerouteConfig = .init()) { self.config = config }

    /// Whether a refresh is due at `now` (seconds, any clock that does not run backwards).
    public func due(now: Double) -> Bool { lastCheck.map { now - $0 >= config.refresh_s } ?? true }

    /// Tile requests per hour of driving over the checks so far (the report #200 asks for).
    public func tilesPerHour() -> Double {
        guard let a = tileLog.first?.t, let b = tileLog.last?.t, b > a else { return Double(tileLog.map(\.tiles).reduce(0, +)) }
        return Double(tileLog.map(\.tiles).reduce(0, +)) / ((b - a) / 3600)
    }

    /// The drive starts: the first refresh is one interval from now (the plan already used the tiles).
    public mutating func begin(now: Double) { lastCheck = now }

    public mutating func record(now: Double, tiles: Int) { lastCheck = now; checks += 1; tileLog.append((now, tiles)); streak = streak == Int.max ? Int.max : streak + 1 }

    /// A refresh got no usable data (no network, a failed tile, the monthly allowance): typical speeds apply and nothing is decided.
    public mutating func missed(now: Double, tiles: Int) { lastCheck = now; misses += 1; tileLog.append((now, tiles)); streak = 0 }

    /// `old`: the rest of the route being driven under the new overlay (`Engine.remaining`); `new`: the best route from here under it;
    /// `newClosed`: closed roads the new route still uses.
    public mutating func decide(now: Double, old: RemainingTime, new: Route, newClosed: Int) -> TrafficRerouteDecision {
        if let r = lastReroute, now - r < config.cooldown_s { return .stay }
        let saving = old.duration_s - new.duration_s
        let closure = old.closedAhead > 0 && newClosed == 0
        let confirmed = streak >= config.confirmAfterMiss
        guard closure || (confirmed && saving > config.minSaving_s && old.duration_s >= config.minRemaining_s) else { return .stay }
        lastReroute = now; reroutes += 1
        return .reroute(saving_s: saving, closure: closure)
    }
}
