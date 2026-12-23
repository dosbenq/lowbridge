// The departure that route requests carry (NAV-22, moved here from the app in NAV-25b so it can be tested): depart-at, arrive-by, and the
// departure the arrive-by solver is trying or settled on. Process-wide shared state that several requests can touch, so it is lock-guarded.
import Foundation

public final class DepartureOverride: @unchecked Sendable {
    public static let shared = DepartureOverride()
    public init() {}
    private let lock = NSLock()
    private var _departAt: Date?, _arriveBy: Date?, _explicit: Date?, _hint = 0.0, _suspended = false, _generation = 0

    /// The chosen timing: both nil is "leave now" and clears everything.
    public func set(departAt: Date?, arriveBy: Date?) {
        lock.lock(); defer { lock.unlock() }
        _explicit = nil; _hint = 0; _generation += 1
        _departAt = departAt; _arriveBy = departAt == nil ? arriveBy : nil
    }
    /// While navigating the plan is the car's: requests leave now.
    public var suspended: Bool { get { lock.lock(); defer { lock.unlock() }; return _suspended } set { lock.lock(); _suspended = newValue; lock.unlock() } }

    /// Counts the timing changes (`set`). A request notes it when it begins and writes its departure only with that number: once the timing
    /// changed, a request that began before is stale and its writes are dropped (#372).
    public var generation: Int { lock.lock(); defer { lock.unlock() }; return _generation }

    /// The departure the arrive-by solver is trying (or settled on). A write from an older generation is ignored; returns whether it was kept.
    @discardableResult
    public func setExplicit(_ d: Date?, hint: Double? = nil, generation: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == _generation else { return false }
        _explicit = d; if let hint { _hint = hint }
        return true
    }

    /// The departure a request sent now would carry; nil: leave now.
    public func departure(now: Date = Date()) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard !_suspended else { return nil }
        let d: Date?
        if let e = _explicit { d = e } else if let a = _departAt { d = a } else if let a = _arriveBy { d = a.addingTimeInterval(-_hint) } else { d = nil }
        guard let d, d.timeIntervalSince(now) > 60 else { return nil }
        return d
    }

    /// ISO 8601 with the device's offset, as `departure_time` wants it.
    public var iso: String? {
        departure().map { d in
            let f = ISO8601DateFormatter(); f.timeZone = .current; f.formatOptions = [.withInternetDateTime]
            return f.string(from: d)
        }
    }
}
