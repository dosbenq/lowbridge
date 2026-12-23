import Foundation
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

    // NAV-25: edits to the stop list while driving. A stop already reached (`passed` of them, still at the front of the list until the
    // next route is accepted and `commit` drops them) must never be moved, removed or have a new stop put before it: `commit` drops
    // the first `passed` stops, so anything else at the front would be dropped in their place and a reached stop would come back.

    /// Where a stop goes: its natural place by distance along the route, but never before the reached stops.
    public static func insertionIndex(natural: Int, passed: Int, count: Int) -> Int { min(max(natural, max(passed, 0)), count) }

    /// Moves the stops at `from` to `to` (the SwiftUI `onMove` convention: the index in the list before removal). Refused (false, list
    /// unchanged) when it touches a reached stop.
    @discardableResult
    public static func move<S>(_ stops: inout [S], from: IndexSet, to: Int, passed: Int) -> Bool {
        guard !from.isEmpty, from.allSatisfy({ $0 >= max(passed, 0) && $0 < stops.count }), to >= max(passed, 0), to <= stops.count else { return false }
        let moving = from.sorted().map { stops[$0] }
        let before = from.filter { $0 < to }.count
        for i in from.sorted().reversed() { stops.remove(at: i) }
        stops.insert(contentsOf: moving, at: to - before)
        return true
    }

    /// Removes the stops at `at`; refused when one is a reached stop.
    @discardableResult
    public static func remove<S>(_ stops: inout [S], at: IndexSet, passed: Int) -> Bool {
        guard !at.isEmpty, at.allSatisfy({ $0 >= max(passed, 0) && $0 < stops.count }) else { return false }
        for i in at.sorted().reversed() { stops.remove(at: i) }
        return true
    }
}
