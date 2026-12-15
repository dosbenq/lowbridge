// Start heading (LB-034): after a missed turn the driver should continue forward, not U-turn at the start.
import Foundation

/// Added (ms) to a starting edge that runs against the heading; large, so a U-turn wins only when nothing else reaches the destination.
let uTurnPenaltyMs: Int64 = 6 * 3_600_000

extension Engine {
    /// Penalty per starting edge whose direction at `p` differs from `heading` (degrees from true north) by more than 90 degrees.
    func startPenalties(_ edges: [Int], at p: LL, heading: Double) -> [Int: Int64] {
        var out: [Int: Int64] = [:]
        let h = heading.truncatingRemainder(dividingBy: 360)
        for e in edges {
            let pts = graph.shape(e)
            // The shape segment closest to the snapped point gives the direction of travel there.
            let k = (1..<pts.count).min { dist(p, pts[$0 - 1]) + dist(p, pts[$0]) - dist(pts[$0 - 1], pts[$0]) <
                                          dist(p, pts[$1 - 1]) + dist(p, pts[$1]) - dist(pts[$1 - 1], pts[$1]) } ?? 1
            let d = abs(bearing(pts[k - 1], pts[k]) - h).truncatingRemainder(dividingBy: 360)
            if min(d, 360 - d) > 90 { out[e] = uTurnPenaltyMs }
        }
        return out
    }
}
