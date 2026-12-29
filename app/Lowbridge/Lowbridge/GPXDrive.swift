import CoreLocation
import Foundation
import LowbridgeGuidance
import QuartzCore

/// NAV-17: replays a GPX track as the car's fixes with no route (free drive) or beside one, for the simulator. Debug only, off unless
/// launched with `-gpxDrive <file>`; `-gpxSpeed <n>` plays it n times faster (gaps shrink too, so dropout tests run at 1).
///
/// The fixes go to `RouteModel.fix`, the entry real GPS uses, with the course and speed worked out from the track and the timestamps of
/// the file honoured: a gap between two points in the file is a gap in the fixes (a tunnel). A point may carry `<acc>metres</acc>` for
/// its horizontal accuracy (an urban canyon, a car park). Real fixes are dropped while it plays (as `SimDrive` does).
@MainActor
final class GPXDrive {
    static let shared = GPXDrive()
    private(set) var active = false
    private var task: Task<Void, Never>?

    struct Point { var lat: Double, lon: Double, t: Double, acc: Double }

    static func parse(_ gpx: String) -> [Point] {
        let pts = try! NSRegularExpression(pattern: #"<trkpt\s+lat="([-\d.]+)"\s+lon="([-\d.]+)"\s*>(.*?)</trkpt>"#, options: [.dotMatchesLineSeparators])
        let time = try! NSRegularExpression(pattern: #"<time>([^<]+)</time>"#), acc = try! NSRegularExpression(pattern: #"<acc>([\d.]+)</acc>"#)
        let iso = ISO8601DateFormatter()
        func first(_ r: NSRegularExpression, _ s: String) -> String? {
            r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } }
        }
        var out: [Point] = [], n = 0.0
        for m in pts.matches(in: gpx, range: NSRange(gpx.startIndex..., in: gpx)) {
            guard let a = Range(m.range(at: 1), in: gpx), let b = Range(m.range(at: 2), in: gpx), let c = Range(m.range(at: 3), in: gpx),
                  let lat = Double(gpx[a]), let lon = Double(gpx[b]) else { continue }
            let body = String(gpx[c])
            let t = first(time, body).flatMap { iso.date(from: $0)?.timeIntervalSince1970 } ?? n
            out.append(Point(lat: lat, lon: lon, t: t, acc: first(acc, body).flatMap(Double.init) ?? 5)); n += 1
        }
        return out
    }

    func launch() {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-gpxDrive"), i + 1 < a.count, let text = try? String(contentsOfFile: a[i + 1], encoding: .utf8) else { return }
        let mult = a.firstIndex(of: "-gpxSpeed").flatMap { $0 + 1 < a.count ? Double(a[$0 + 1]) : nil } ?? 1
        let pts = Self.parse(text)
        guard pts.count > 1 else { return }
        active = true
        task = Task { [self] in
            try? await Task.sleep(for: .seconds(a.firstIndex(of: "-gpxDelay").flatMap { $0 + 1 < a.count ? Double(a[$0 + 1]) : nil } ?? 5))
            let t0 = CACurrentMediaTime()
            var prev: Point?
            NSLog("GPX_DRIVE start %d points, x%.0f", pts.count, mult)
            for p in pts {
                let due = (p.t - pts[0].t) / mult
                let wait = due - (CACurrentMediaTime() - t0)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if Task.isCancelled { break }
                var course = -1.0, speed = -1.0
                if let q = prev, p.t > q.t {
                    let from = CLLocation(latitude: q.lat, longitude: q.lon), to = CLLocation(latitude: p.lat, longitude: p.lon)
                    // the course and speed of the leg only when the points are close in time: after a gap they say nothing about the car
                    if p.t - q.t <= 5 { speed = from.distance(from: to) / (p.t - q.t); if speed > 0.5 { course = Self.bearing(q, p) } }
                }
                RouteModel.shared.fix(CLLocation(coordinate: .init(latitude: p.lat, longitude: p.lon), altitude: 0, horizontalAccuracy: p.acc, verticalAccuracy: -1,
                                                 course: course, courseAccuracy: course >= 0 ? 5 : -1, speed: speed, speedAccuracy: speed >= 0 ? 0.5 : -1, timestamp: Date()))
                prev = p
            }
            if !Task.isCancelled, let p = prev {  // the recording ends with the car stopped, as far as arrival is concerned
                RouteModel.shared.fix(CLLocation(coordinate: .init(latitude: p.lat, longitude: p.lon), altitude: 0, horizontalAccuracy: p.acc, verticalAccuracy: -1,
                                                 course: -1, courseAccuracy: -1, speed: 0, speedAccuracy: 0.5, timestamp: Date()))
            }
            NSLog("GPX_DRIVE end")
            active = false
        }
    }

    static func bearing(_ a: Point, _ b: Point) -> Double {
        let la = a.lat * .pi / 180, lb = b.lat * .pi / 180, d = (b.lon - a.lon) * .pi / 180
        let y = sin(d) * cos(lb), x = cos(la) * sin(lb) - sin(la) * cos(lb) * cos(d)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}
