// Lane estimator (LB-069, concept UI-4): which lane the car is in, as a probability per lane, from anchors, detected
// lane changes, GPS lateral offset and lane-count changes. No UI, Foundation only.
//
// A discrete Bayes filter (the forward pass of a hidden Markov model) over (lane, GPS lateral bias). The bias is a
// first-order Gauss-Markov process on a grid: phone GPS and OSM centerline errors last tens of seconds to minutes, so
// fixes are not independent; tracking the bias keeps 1 Hz fixes from adding up to false certainty. Lanes are numbered
// 0 = leftmost, as `LaneGuidance.lanes` (LB-029). The UI draws the car in a lane only when `estimate.lane` is non-nil,
// i.e. one lane holds at least `displayThreshold` (80%) of the probability; otherwise the lane is "unknown".
import Foundation

public struct LaneEstimate: Equatable {
    public var probabilities: [Double]  // per lane, left to right, sums to 1
    public var confidence: Double       // the largest probability
    public var lane: Int?               // the most likely lane when confidence >= the display threshold; nil = unknown, draw no lanes

    /// The display rule: a lane only when one lane holds at least `threshold` of the probability.
    public init(probabilities: [Double], threshold: Double = 0.8) {
        self.probabilities = probabilities
        confidence = probabilities.max() ?? 0
        lane = confidence >= threshold ? probabilities.firstIndex(of: confidence) : nil
    }
}

public enum LaneSide: Equatable { case left, right }

public struct LaneEstimator {
    public struct Params: Equatable {
        public var laneWidth_m = 3.6
        public var displayThreshold = 0.8
        /// GPS lateral error = bias (Gauss-Markov: `biasSigma_m`, `biasTau_s`; includes OSM centerline error) + white noise.
        public var biasSigma_m = 3.0, biasTau_s = 120.0
        public var whiteSigmaFloor_m = 1.5   // white noise sigma is max(floor, accuracy / 2)
        public var maxAccuracy_m = 20.0      // fixes reporting worse accuracy are ignored
        public var gpsOutlier = 0.05         // chance a fix is unrelated to the lane (multipath, a jump)
        /// Chance that a reported lane change is real (the detector's precision as the estimator assumes it).
        public var laneChangePrecision = 0.8
        /// Lane changes the detector misses, per km per direction: mass that leaks to each neighbour as the car moves.
        public var missedChangesPerKm = 0.1
        /// Chance an anchor is right (the car is in one of the anchor's lanes).
        public var anchorReliability = 0.9
        public init() {}
    }

    public let params: Params
    public private(set) var laneCount: Int
    private var p: [[Double]]                          // p[lane][bias cell]
    private var kernel: (dt: Double, rows: [[(Int, Double)]])?
    private static let biasStep = 0.5, biasHalf = 20   // grid -10 ... +10 m
    private var biases: [Double] { (-Self.biasHalf...Self.biasHalf).map { Double($0) * Self.biasStep } }

    /// Starts with no knowledge: every lane equally likely.
    public init(laneCount: Int, params: Params = Params()) {
        self.params = params
        self.laneCount = max(laneCount, 1)
        p = []
        reset(lanes: Array(repeating: 1, count: self.laneCount))
    }

    public var estimate: LaneEstimate {
        LaneEstimate(probabilities: marginal, threshold: params.displayThreshold)
    }

    public var marginal: [Double] { p.map { $0.reduce(0, +) } }

    // MARK: Evidence

    /// A known moment, e.g. just after a right turn (`lanes: [count - 1]`) or an on-ramp merge from the right: the car is in
    /// one of `lanes` of a road with `laneCount` lanes (with `anchorReliability`). Replaces what came before, as it marks
    /// a new road, and resets the GPS bias to its prior.
    public mutating func anchor(lanes: [Int], laneCount: Int) {
        self.laneCount = max(laneCount, 1)
        let ok = Set(lanes.filter { $0 >= 0 && $0 < self.laneCount })
        let r = ok.isEmpty ? 0 : params.anchorReliability
        reset(lanes: (0..<self.laneCount).map { (ok.contains($0) ? r / Double(ok.count) : 0) + (1 - r) / Double(self.laneCount) })
    }

    /// A lane change reported by the detector (LB-070). A change off the edge of the road is impossible, so there the report
    /// counts as a false alarm and that lane loses weight; elsewhere the mass moves one lane with `laneChangePrecision`.
    public mutating func laneChange(_ toward: LaneSide, precision: Double? = nil) {
        let c = precision ?? params.laneChangePrecision, d = toward == .left ? -1 : 1
        var q = zeros(laneCount)
        for i in 0..<laneCount {
            let j = i + d
            if j >= 0 && j < laneCount { add(&q[j], p[i], c); add(&q[i], p[i], 1 - c) } else { add(&q[i], p[i], 1 - c) }
        }
        set(q)
    }

    /// One GPS fix: `lateral_m` is the signed offset from the road's centerline (positive to the right of travel; see
    /// `lateralOffset`), `accuracy_m` the reported horizontal accuracy.
    public mutating func gps(lateral_m: Double, accuracy_m: Double) {
        guard accuracy_m > 0, accuracy_m <= params.maxAccuracy_m, lateral_m.isFinite else { return }
        let s = max(params.whiteSigmaFloor_m, accuracy_m / 2), bs = biases
        let floor = params.gpsOutlier / (Double(laneCount) * params.laneWidth_m + 20)  // uniform over the road plus margin
        var q = p
        for i in 0..<laneCount {
            let c = (Double(i) - Double(laneCount - 1) / 2) * params.laneWidth_m
            for k in bs.indices {
                let e = (lateral_m - c - bs[k]) / s
                q[i][k] *= (1 - params.gpsOutlier) * exp(-e * e / 2) / (s * 2.5066) + floor
            }
        }
        set(q)
    }

    /// Time and distance since the last call: the bias drifts (Gauss-Markov) and missed lane changes leak to neighbours.
    public mutating func advance(dt_s: Double, distance_m: Double) {
        if dt_s > 0 {
            let a = exp(-dt_s / params.biasTau_s), sd = params.biasSigma_m * (1 - a * a).squareRoot(), bs = biases
            if sd > 1e-6 {
                if kernel?.dt != dt_s {  // transition b -> a*b + N(0, sd) on the grid, sparse rows; fixes come at a steady rate
                    kernel = (dt_s, bs.map { b in
                        let r = bs.indices.map { (k: $0, w: exp(-pow((bs[$0] - a * b) / sd, 2) / 2)) }.filter { $0.w > 1e-9 }
                        let t = r.reduce(0) { $0 + $1.w }
                        return r.map { ($0.k, $0.w / t) }
                    })
                }
                let rows = kernel!.rows
                p = p.map { row in
                    var out = [Double](repeating: 0, count: row.count)
                    for k in row.indices where row[k] > 0 { for (k2, w) in rows[k] { out[k2] += row[k] * w } }
                    return out
                }
            }
        }
        if distance_m > 0 && laneCount > 1 {
            let leak = min(params.missedChangesPerKm * distance_m / 1000, 0.25)
            var q = zeros(laneCount)
            for i in 0..<laneCount {
                var stay = 1.0
                for j in [i - 1, i + 1] where j >= 0 && j < laneCount { add(&q[j], p[i], leak); stay -= leak }
                add(&q[i], p[i], stay)
            }
            p = q
        }
    }

    // MARK: Lane-count changes (from the map: lanes, placement, turn:lanes merge_to_*)

    /// A lane begins on `side`. The car is not in it yet.
    public mutating func laneAdded(on side: LaneSide) {
        if side == .left { p.insert(zeros(1)[0], at: 0) } else { p.append(zeros(1)[0]) }
        laneCount += 1
    }

    /// The lane on `side` ends and merges into its neighbour: a car in it is now in the neighbour.
    public mutating func laneEnds(on side: LaneSide) {
        guard laneCount > 1 else { return }
        if side == .left { let r = p.removeFirst(); add(&p[0], r, 1) } else { let r = p.removeLast(); add(&p[laneCount - 2], r, 1) }
        laneCount -= 1
    }

    /// The lane on `side` leaves (an exit-only lane) and the car stayed on the road: the car was not in it.
    public mutating func laneLeaves(on side: LaneSide) {
        guard laneCount > 1 else { return }
        if side == .left { p.removeFirst() } else { p.removeLast() }
        laneCount -= 1
        set(p)
    }

    /// The car took a branch (exit, fork) fed by `lanes` of the current road: keep those, in order, as the new road's lanes.
    public mutating func keepOnly(lanes: [Int]) {
        let ok = lanes.filter { $0 >= 0 && $0 < laneCount }.sorted()
        guard !ok.isEmpty else { return }
        p = ok.map { p[$0] }
        laneCount = ok.count
        set(p)
    }

    // MARK: Geometry

    /// Signed lateral offset of `fix` from the route line at `snapped` (from `RouteTracker`), positive to the right of
    /// `bearing` (degrees from north).
    public static func lateralOffset(fix: GeoPoint, snapped: GeoPoint, bearing: Double) -> Double {
        let east = (fix.longitude - snapped.longitude) * cos(snapped.latitude * .pi / 180) * 111_195
        let north = (fix.latitude - snapped.latitude) * 111_195
        let b = bearing * .pi / 180
        return east * cos(b) - north * sin(b)  // the right-hand normal of (sin b, cos b) is (cos b, -sin b)
    }

    // MARK: Internals

    private func zeros(_ n: Int) -> [[Double]] { Array(repeating: Array(repeating: 0, count: biases.count), count: n) }

    private func add(_ a: inout [Double], _ b: [Double], _ w: Double) { for k in a.indices { a[k] += w * b[k] } }

    /// Normalise; if every state was ruled out (contradicting evidence), start again from no knowledge.
    private mutating func set(_ q: [[Double]]) {
        let t = q.reduce(0) { $0 + $1.reduce(0, +) }
        if t > 1e-300 && t.isFinite { p = q.map { $0.map { $0 / t } } } else { reset(lanes: Array(repeating: 1, count: laneCount)) }
    }

    /// Lane weights `w` with the bias at its stationary prior.
    private mutating func reset(lanes w: [Double]) {
        let bs = biases, prior = bs.map { exp(-pow($0 / params.biasSigma_m, 2) / 2) }
        let pt = prior.reduce(0, +), wt = w.reduce(0, +)
        p = w.map { l in prior.map { l / wt * $0 / pt } }
    }
}
