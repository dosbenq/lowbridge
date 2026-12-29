import Foundation
import LowbridgeEngine

/// Reroute on live traffic and closures while driving (LB-200, NAV-2). Pure policy plus one comparison step; the app supplies the
/// engine, the flow tiles and the clock, so a replay test runs the whole decision with synthetic tiles and no network.
///
/// Every `refresh_s` (50 s: tiles live 60 s and the next ones must arrive before the last run out, NAV-23b) the app brings the flow tiles ahead up to date and calls `check`: the rest of the route being driven and the best
/// route from the car's place are costed under the same overlay, by the same engine. A route that saves more than `minSaving_s` is
/// offered to the driver, who decides; no answer keeps the route (`automatic` takes it without asking). When the route ahead uses a
/// road the overlay closes and the new route does not, the new route is taken at once. After a reroute nothing is proposed for
/// `cooldown_s`, so a jam that moves does not flip the route back and forth.
public struct TrafficRerouteConfig: Equatable {
    public var refresh_s = 50.0, minSaving_s = 120.0, cooldown_s = 300.0
    /// Only look at routes with at least this much left (a reroute near the end gains nothing).
    public var minRemaining_s = 300.0
    /// After a refresh that got no data, this many fresh refreshes in a row are needed before a saving (not a closure) can change the route:
    /// a flaky connection must not make the route flip back and forth.
    public var confirmAfterMiss = 2
    /// The setting "switch to faster routes by itself". Off: the driver is asked. Closed roads are not affected.
    public var automatic = false
    /// How long an offer stands.
    public var offer_s = 12.0
    /// An offer is made only with the fork (where the new route leaves this one) at least this far ahead, in metres and in seconds at
    /// the car's speed: there must be time to hear it, decide and change lanes.
    public var offerLead_m = 250.0, offerLead_s = 20.0
    /// An offer ends when the car gets this close to the fork.
    public var offerEnd_m = 80.0, offerEnd_s = 5.0
    /// After "keep my route" (or no answer) nothing is offered for `cooldown_s`, and for `remember_s` only a route that saves
    /// `minSaving_s` more than the one turned down.
    public var remember_s = 1200.0
    public init() {}
}

/// A faster route put in front of the driver. `forkRemaining_m` is guidance's distance left to the destination at the fork, so the
/// distance to the fork is the distance left now minus this.
public struct FasterRouteOffer: Equatable {
    public var saving_s: Double, forkRemaining_m: Double
    public var shown: Double, until: Double
}

public enum TrafficRerouteDecision: Equatable {
    case stay
    /// Take `route`. `saving_s` is negative for a closure that forces a longer way round.
    case reroute(saving_s: Double, closure: Bool)
    /// `route` is faster: ask the driver (`propose`).
    case offer(saving_s: Double)

    /// What the voice says (one short sentence).
    public var prompt: String? {
        if case .offer(let s) = self { return "There's a faster route, saving \(Self.minutes(s)) minutes. Tap Switch to take it." }
        guard case .reroute(let s, let closure) = self else { return nil }
        let m = Int((abs(s) / 60).rounded())
        if closure { return s >= 0 && m >= 1 ? "A road ahead is closed. Taking a faster way, saving \(m) minutes." : "A road ahead is closed. Taking another route." }
        return "Traffic ahead. Taking a faster route, saving \(max(m, 1)) minutes."
    }

    /// Whole minutes a saving is shown and said as.
    public static func minutes(_ s: Double) -> Int { max(Int((s / 60).rounded()), 1) }
}

public struct TrafficRerouter {
    public var config: TrafficRerouteConfig
    public private(set) var lastCheck: Double?, lastReroute: Double?
    /// (time, flow tiles requested) per refresh, for the budget report.
    public private(set) var tileLog: [(t: Double, tiles: Int)] = []
    public private(set) var checks = 0, reroutes = 0, misses = 0
    /// The offer the driver has not answered yet.
    public private(set) var offer: FasterRouteOffer?
    private var declined: (saving_s: Double, at: Double)?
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
    /// `newClosed`: closed roads the new route still uses. `.offer` changes nothing until it is put up with `propose`.
    /// `accepted_s`: seconds over the fastest that the route being driven was chosen with (the driver's usual way, `Route.usual`); a
    /// faster road has to save that much on top before it counts, so the choice is not undone at the first refresh.
    public mutating func decide(now: Double, old: RemainingTime, new: Route, newClosed: Int, accepted_s: Double = 0) -> TrafficRerouteDecision {
        if let r = lastReroute, now - r < config.cooldown_s { return .stay }
        let saving = old.duration_s - new.duration_s
        let closure = old.closedAhead > 0 && newClosed == 0
        let confirmed = streak >= config.confirmAfterMiss
        guard closure || (confirmed && saving > config.minSaving_s + accepted_s && old.duration_s >= config.minRemaining_s) else { return .stay }
        if !closure && !config.automatic {
            if let d = declined, now - d.at < config.cooldown_s || (now - d.at < config.remember_s && saving < d.saving_s + config.minSaving_s) { return .stay }
            return .offer(saving_s: saving)
        }
        lastReroute = now; reroutes += 1; offer = nil
        return .reroute(saving_s: saving, closure: closure)
    }

    /// Puts an offer up, or brings the one up to date (its clock keeps running). `forkAhead_m`: how far ahead the new route leaves this
    /// one; `remaining_m`: guidance's distance left now. False, and nothing changes, when the fork is too close to decide about.
    public mutating func propose(saving_s: Double, forkAhead_m: Double, remaining_m: Double, speed_mps: Double, now: Double) -> Bool {
        guard forkAhead_m >= max(config.offerLead_m, speed_mps * config.offerLead_s) else { return false }
        offer = FasterRouteOffer(saving_s: saving_s, forkRemaining_m: remaining_m - forkAhead_m, shown: offer?.shown ?? now, until: offer?.until ?? now + config.offer_s)
        return true
    }

    /// Ends an offer whose time is up or whose fork is here: no answer keeps the route. True when one ended.
    public mutating func expire(now: Double, remaining_m: Double, speed_mps: Double) -> Bool {
        guard let o = offer, now >= o.until || remaining_m - o.forkRemaining_m < max(config.offerEnd_m, speed_mps * config.offerEnd_s) else { return false }
        keep(now: now)
        return true
    }

    /// "Keep my route".
    public mutating func keep(now: Double) {
        guard let o = offer else { return }
        declined = (o.saving_s, now); offer = nil
    }

    /// "Switch". False when there is no offer to take.
    public mutating func accept(now: Double) -> Bool {
        guard offer != nil else { return false }
        offer = nil; declined = nil; lastReroute = now; reroutes += 1
        return true
    }

    /// The offer no longer applies (the saving went, the route changed): not a "no" from the driver.
    public mutating func withdraw() { offer = nil }
}
