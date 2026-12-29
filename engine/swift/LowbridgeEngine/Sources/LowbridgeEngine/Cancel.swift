// Cooperative cancellation of a route request (#155). The caller keeps the token and calls `cancel()` from any thread; the
// engine polls it between its searches and every `pollEvery` loop iterations inside one, so a cancelled request ends within
// a few ms even on a long trip, and answers with the error code `cancelled` (never a partial route or alternatives list).
import Foundation

public final class CancelToken: @unchecked Sendable {
    /// Loop iterations of a search between two polls (about 0.1 ms of search each at the start of the work, so well under 1 ms).
    static let pollEvery = 1024
    private let lock = NSLock()
    private var on = false
    private var tripAfter: Int?  // tests: becomes cancelled at this poll, so a cancel lands at a known point without sleeping
    private(set) var polls = 0

    public init() {}
    init(cancelAtPoll n: Int) { tripAfter = n }

    public func cancel() { lock.withLock { on = true } }

    public var isCancelled: Bool {
        lock.withLock {
            polls += 1
            if let n = tripAfter, polls >= n { on = true }
            return on
        }
    }
}

extension RouteError {
    public static let cancelled = RouteError(code: "cancelled", message: "request cancelled")
}

/// What one request carries through `compute`: its cost model (reported in `meta.cost_model`) and its token. Local to the request.
final class RequestContext {
    var tollUnavoidable = false  // the ordinary route is being taken because avoiding its tolls would not save them (Engine.swift)
    var model = "base"
    var intersections = false  // turn and intersection costs applied (meta.intersection_costs)
    var calmScale: Double?  // ND-6: set while a calm search runs (CalmRoutes.swift)
    var leftMs: Int64?  // set while a search that avoids hard lefts runs (HardLefts.swift)
    var usual: (turns: UsualTurns, ms: Int64)?  // set while a search that prefers the usual roads runs (UsualWays.swift)
    var traffic: TrafficApplied?  // LB-199: what the request's traffic overlay did (Traffic.swift)
    let cancel: CancelToken?
    init(cancel: CancelToken?) { self.cancel = cancel }
    var cancelled: Bool { cancel?.isCancelled == true }
}

/// What `compute` produces: the best route and, with `options.alternatives` > 0, the best route followed by its alternatives.
struct Computed {
    var route: Route
    var routes: [Route]? = nil
}
