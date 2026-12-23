import Foundation
import LowbridgeEngine

/// Made-up live traffic for the simulator and tests (NAV-2): the app's launch argument `-trafficFixture "jam=20:45:35,closure=60:61.5:90"`
/// puts a jam (km from the route start, km, percent of free flow) and a closure (km, km, seconds after the drive starts) on the planned route.
/// They are served as real flow tiles (`SyntheticFlow`), so the decoder, matcher, cache, overlay, ETA and reroute run as with TomTom,
/// with no request to anyone.
public final class FixtureTraffic: @unchecked Sendable {
    public struct Spec: Equatable {
        public var jam: (from: Double, to: Double, pct: Double)?
        public var closure: (from: Double, to: Double, after_s: Double)?
        /// NAV-23: `map=1` also serves flow for the roads on the map the driver is looking at (the app hands them over with `setArea`), so
        /// the traffic layer can be screenshotted anywhere, without a route. Made up like the rest; no TomTom data.
        public var map = false
        public init?(_ s: String) {
            for part in s.split(separator: ",") {
                let kv = part.split(separator: "=")
                if kv.count == 2, kv[0] == "map" { map = kv[1] == "1"; continue }
                let v = kv.count == 2 ? kv[1].split(separator: ":").compactMap { Double($0) } : []
                guard v.count == 3 else { continue }
                if kv[0] == "jam" { jam = (v[0], v[1], v[2]) } else if kv[0] == "closure" { closure = (v[0], v[1], v[2]) }
            }
            if jam == nil && closure == nil && !map { return nil }
        }
        public static func == (a: Spec, b: Spec) -> Bool { a.jam?.0 == b.jam?.0 && a.jam?.1 == b.jam?.1 && a.closure?.0 == b.closure?.0 && a.map == b.map }
    }

    public let spec: Spec
    private let lock = NSLock()
    private var jam: [SyntheticFlow.Piece] = [], closure: [SyntheticFlow.Piece] = [], area: [SyntheticFlow.Piece] = []
    private var driveStart: Double?
    private let clock: @Sendable () -> Double
    public private(set) var tileRequests = 0

    public init(_ spec: Spec, clock: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }) { self.spec = spec; self.clock = clock }

    /// Places the jam and the closure on `route` (the trip's first route at typical speeds).
    public func arm(route: Route) {
        lock.withLock {
            jam = spec.jam.map { SyntheticFlow.stretch(of: route, fromM: $0.from * 1000, toM: $0.to * 1000, rel: $0.pct / 100, id: "fx-jam") } ?? []
            closure = spec.closure.map { SyntheticFlow.stretch(of: route, fromM: $0.from * 1000, toM: $0.to * 1000, rel: 0.05, closed: true, id: "fx-closed") } ?? []
            driveStart = nil
        }
    }
    /// NAV-23 (`map=1`): the made-up flow on the roads in view, replacing the last set.
    public func setArea(_ pieces: [SyntheticFlow.Piece]) { lock.withLock { area = pieces } }

    /// The drive began: the closure appears `after_s` seconds from now.
    public func startDrive() { lock.withLock { if driveStart == nil { driveStart = clock() } } }
    public var closureActive: Bool { lock.withLock { activeClosure } }
    private var activeClosure: Bool { guard let c = spec.closure, let s = driveStart else { return false }; return clock() - s >= c.after_s }

    public var transport: LiveTraffic.Transport {
        { [self] id, _ in
            lock.withLock {
                tileRequests += 1
                let pieces = jam + (activeClosure ? closure : []) + area
                return (SyntheticFlow.tile(id, SyntheticFlow.touching(id, pieces)), "public, max-age=10")
            }
        }
    }
}
