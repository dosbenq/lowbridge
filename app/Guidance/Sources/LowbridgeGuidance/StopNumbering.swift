import LowbridgeEngine

/// Stop numbers stay the trip's own (LB-105, #121, #161): whenever a route is requested during navigation, for any reason
/// (reroute, a stop added, removed or moved, vehicle or avoid change), the remaining stops are sent with their original numbers.
public enum StopNumbering {
    /// Stops of `route` already arrived at when the tracker's upcoming maneuver is `step`.
    public static func passed(route: Route?, step: Int) -> Int {
        (route?.maneuvers.prefix(step) ?? []).filter { $0.type == "arrive_waypoint" }.count
    }

    /// Trip numbers for `count` remaining stops after `reached` stops were dropped: `reached + i + 1`.
    public static func numbers(reached: Int, count: Int) -> [Int] {
        count > 0 ? (0..<count).map { reached + $0 + 1 } : []
    }

    /// Bookkeeping once a route through the remaining stops was accepted: drops the `passed` stops reached and counts them,
    /// so the next request neither routes them again nor renumbers the rest. One path for reroute and recompute (#161).
    public static func commit<S>(passed: Int, stops: inout [S], reached: inout Int) {
        let n = min(max(passed, 0), stops.count)
        stops.removeFirst(n)
        reached += n
    }
}
