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
}
