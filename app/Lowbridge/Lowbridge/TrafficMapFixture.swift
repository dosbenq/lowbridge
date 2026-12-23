import CoreLocation
import LowbridgeEngine
import MapLibre

/// NAV-23: `-trafficFixture "map=1"` (with `-camera lat,lon,zoom`) paints made-up flow on the roads the map shows, in any city, without a
/// route: the roads in view are read from the map's own road layers and given a speed per direction from a hash of where they are
/// (clusters of slow road about a kilometre across, the opposite direction mostly free), plus one closed street. The pieces go through
/// `FixtureTraffic` as real flow tiles, so the cache, decoder, store and layer run as with TomTom. No request to anyone, no TomTom data.
@MainActor enum TrafficMapFixture {
    static func pieces(_ map: MLNMapView) -> [SyntheticFlow.Piece] {
        var out: [SyntheticFlow.Piece] = [], closed = false
        func mix(_ a: Int, _ b: Int, _ c: Int) -> Int {
            var h = UInt64(truncatingIfNeeded: a) &* 0x9E3779B97F4A7C15 ^ UInt64(truncatingIfNeeded: b) &* 0xC2B2AE3D27D4EB4F ^ UInt64(c) &* 0x165667B19E3779F9
            h ^= h >> 29; h = h &* 0xBF58476D1CE4E5B9; h ^= h >> 32
            return Int(h % 100)
        }
        func rel(_ p: Int, _ major: Bool) -> Double {  // most road is free flow; arterials and highways jam in clusters, side streets rarely
            major ? (p < 5 ? 0.12 : p < 14 ? 0.33 : p < 30 ? 0.58 : 0.92) : (p < 2 ? 0.33 : p < 7 ? 0.58 : 0.92)
        }
        let layers: Set<String> = ["highway", "major", "minor"]
        for f in map.visibleFeatures(in: map.bounds, styleLayerIdentifiers: layers) {
            let polylines: [MLNPolyline] = (f as? MLNMultiPolylineFeature)?.polylines ?? ((f as? MLNPolylineFeature).map { [$0] } ?? [])
            for pl in polylines where pl.pointCount >= 2 {
                var c = [CLLocationCoordinate2D](repeating: .init(), count: Int(pl.pointCount))
                pl.getCoordinates(&c, range: NSRange(location: 0, length: c.count))
                let mid = c[c.count / 2], ix = Int((mid.longitude * 80).rounded(.down)), iy = Int((mid.latitude * 100).rounded(.down))
                let major = (f.attribute(forKey: "kind") as? String).map { $0 != "minor_road" && $0 != "other" } ?? true
                let pts = c.map { (lat: $0.latitude, lon: $0.longitude) }
                let isClosure = !closed && !major && c.count >= 3 && abs(mid.latitude - map.centerCoordinate.latitude) < 0.006 && abs(mid.longitude - map.centerCoordinate.longitude) < 0.01
                if isClosure { closed = true }
                let n = out.count
                out.append(.init(pts: pts, rel: isClosure ? 0.05 : rel(mix(ix, iy, 0), major), closed: isClosure, id: "fxm-\(n)"))
                out.append(.init(pts: pts.reversed(), rel: isClosure ? 0.05 : rel(mix(ix, iy, 1) / 2 + 20, major), closed: isClosure, id: "fxm-\(n)r"))
            }
        }
        return out
    }
}
