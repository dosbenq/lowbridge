import Foundation

/// Fixed speed cameras from official open data (Chicago, Montgomery County MD, Baltimore), shipped with the app. The map data
/// has few cameras, so these fill the gap where a public list exists. Built by scripts/cameras/build_cameras.py.
public struct ListedCamera: Equatable {
    public var location: GeoPoint
    public var headings: [Double]  // the directions of travel the list says it watches; empty: not stated
    public var limit_mph: Int?

    public init(location: GeoPoint, headings: [Double], limit_mph: Int?) {
        self.location = location; self.headings = headings; self.limit_mph = limit_mph
    }
}

public enum CameraList {
    /// A camera belongs to the road driven when it is this close to it, heading within this of a watched direction. With no
    /// direction stated it must be closer, so a camera on a cross street is not counted.
    public static let onRoute_m = 35.0, undirected_m = 15.0, heading_deg = 60.0

    public static let bundled: [ListedCamera] = {
        guard let url = Bundle.module.url(forResource: "speed-cameras", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }()

    /// lat, lon, headings, limit_mph, source; tab separated, `#` lines are comments.
    static func parse(_ text: String) -> [ListedCamera] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 4, !line.hasPrefix("#"), let lat = Double(f[0]), let lon = Double(f[1]) else { return nil }
            return ListedCamera(location: GeoPoint(latitude: lat, longitude: lon), headings: f[2].split(separator: ",").compactMap { Double($0) }, limit_mph: Int(f[3]))
        }
    }

    private struct Cell: Hashable { var y: Int, x: Int }
    private static let cell_deg = 0.02, margin_deg = 0.001

    /// The listed cameras the route drives past, each where the route passes it.
    public static func along(_ cameras: [ListedCamera], line: [GeoPoint]) -> [RoadWarning] {
        guard !cameras.isEmpty, line.count > 1 else { return [] }
        func key(_ v: Double) -> Int { Int((v / cell_deg).rounded(.down)) }
        var grid: [Cell: [Int]] = [:]
        for (i, c) in cameras.enumerated() { grid[Cell(y: key(c.location.latitude), x: key(c.location.longitude)), default: []].append(i) }
        var best: [Int: (off: Double, at: Double)] = [:], d = 0.0
        for i in line.indices.dropFirst() {
            let a = line[i - 1], b = line[i], len = RouteTracker.meters(a, b)
            defer { d += len }
            guard len > 0 else { continue }
            let course = Geo.bearing(a, b)
            for y in key(min(a.latitude, b.latitude) - margin_deg)...key(max(a.latitude, b.latitude) + margin_deg) {
                for x in key(min(a.longitude, b.longitude) - margin_deg)...key(max(a.longitude, b.longitude) + margin_deg) {
                    for j in grid[Cell(y: y, x: x)] ?? [] {
                        let c = cameras[j]
                        guard watches(c, course: course) else { continue }
                        let n = Geo.nearest(c.location, a, b)
                        if n.off <= (c.headings.isEmpty ? undirected_m : onRoute_m), n.off < best[j]?.off ?? .infinity { best[j] = (n.off, d + n.t * len) }
                    }
                }
            }
        }
        return best.map { warning(cameras[$0.key], at_m: $0.value.at) }.sorted { $0.at_m < $1.at_m }
    }

    /// Free drive: the cameras nearly dead ahead.
    public static func ahead(_ cameras: [ListedCamera], from here: GeoPoint, course: Double) -> [RoadWarning] {
        cameras.compactMap { c in
            // A cheap box first: this runs on every fix.
            guard abs(c.location.latitude - here.latitude) < 0.02, abs(c.location.longitude - here.longitude) < 0.03, watches(c, course: course) else { return nil }
            let d = RouteTracker.meters(here, c.location), off = Geo.turn(course, Geo.bearing(here, c.location))
            let side = d * sin(off * .pi / 180)
            guard d <= 1200, off <= 25, side <= (c.headings.isEmpty ? undirected_m : onRoute_m) else { return nil }
            return warning(c, at_m: d)
        }
    }

    private static func watches(_ c: ListedCamera, course: Double) -> Bool {
        c.headings.isEmpty || c.headings.contains { Geo.turn($0, course) <= heading_deg }
    }

    private static func warning(_ c: ListedCamera, at_m: Double) -> RoadWarning {
        var w = RoadWarning(kind: .speedCamera, at_m: at_m, location: c.location)
        w.limit = c.limit_mph; w.limitUnit = c.limit_mph == nil ? nil : "mph"
        return w
    }
}
