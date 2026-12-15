import Foundation
import LowbridgeEngine

extension Route {
    /// After a reroute the engine numbers the remaining stops from 1. `offset` is how many stops were already
    /// reached, so "You have arrived at stop 1, X" becomes "stop 3, X" when two were behind us (LB-105).
    /// The engine's wording is pinned by `WaypointTests` ("You have arrived at stop N[, name]"); change both together.
    /// Only the engine's own prefix is touched, never a stop name that happens to contain "stop 1".
    public func numberingStops(from offset: Int) -> Route {
        guard offset > 0 else { return self }
        var r = self
        let prefix = "You have arrived at stop "
        for i in r.maneuvers.indices where r.maneuvers[i].type == "arrive_waypoint" && r.maneuvers[i].instruction.hasPrefix(prefix) {
            let rest = r.maneuvers[i].instruction.dropFirst(prefix.count)
            let digits = rest.prefix { $0.isNumber }
            guard let n = Int(digits) else { continue }
            r.maneuvers[i].instruction = prefix + String(n + offset) + rest.dropFirst(digits.count)
        }
        return r
    }
}
