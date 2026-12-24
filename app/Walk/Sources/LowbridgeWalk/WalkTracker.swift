import Foundation

/// Follows a walker along a route from position fixes: how far along, what comes next, off the route, arrived.
public struct WalkTracker: Sendable {
    public struct Progress: Equatable, Sendable {
        public var along_m: Double
        public var offset_m: Double      // distance from the route
        public var step: Int             // the next step to do (an index into route.steps)
        public var toStep_m: Double
        public var remaining_m: Double
        public var remaining_s: Double
        public var offRoute: Bool
        public var arrived: Bool
    }

    public let route: WalkRoute
    private let cumulative: [Double]
    private var along = 0.0
    private var strayed = 0
    private var arrived = false

    public init(route: WalkRoute) {
        self.route = route
        var sum = 0.0
        var c = [0.0]
        for i in 1..<max(1, route.coordinates.count) {
            sum += metres(route.coordinates[i - 1], route.coordinates[i])
            c.append(sum)
        }
        cumulative = c
    }

    public mutating func update(_ p: WalkPoint, accuracy_m: Double) -> Progress {
        let c = route.coordinates
        // Near where the walker was: a route that goes out and back must not jump to the other leg.
        var best = (d: Double.infinity, along: along)
        var anywhere = best
        for i in 0..<max(0, c.count - 1) {
            let q = project(p, c[i], c[i + 1])
            let a = cumulative[i] + q.t * (cumulative[i + 1] - cumulative[i])
            if q.distance_m < anywhere.d { anywhere = (q.distance_m, a) }
            if a >= along - 40 && a <= along + 120 && q.distance_m < best.d { best = (q.distance_m, a) }
        }
        let slack = max(25, min(accuracy_m, 60) + 15)
        if anywhere.d <= slack && (best.d > slack || anywhere.d + 10 < best.d) { best = anywhere }  // skipped ahead, or walked back
        // A poor fix says little about leaving the route.
        if best.d > slack {
            if accuracy_m <= 50 { strayed += 1 }
        } else {
            strayed = 0
            along = best.along
        }
        let total = cumulative.last ?? 0
        if accuracy_m <= 50, total - along < 15, best.d <= slack { arrived = true }
        // A step is done once it is 8 m behind.
        let next = route.steps.firstIndex { $0.at_m > along - 8 && $0.kind != .depart } ?? max(0, route.steps.count - 1)
        let remaining = max(0, total - along)
        return Progress(along_m: along, offset_m: best.d, step: next, toStep_m: max(0, (route.steps.indices.contains(next) ? route.steps[next].at_m : total) - along),
                        remaining_m: remaining, remaining_s: total > 0 ? route.duration_s * remaining / total : 0,
                        offRoute: strayed >= 3, arrived: arrived)
    }
}
