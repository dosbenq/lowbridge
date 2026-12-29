// lowbridge-walk <tiles folder> <lat,lon> <lat,lon>: routes a walk over `<folder>/<x>/<y>.walk` tiles and prints it.
// lowbridge-walk <tiles folder> <lat,lon> parking: prints where to look for street parking near the point.
import Foundation
import LowbridgeWalk

let args = Array(CommandLine.arguments.dropFirst())
func point(_ s: String) -> WalkPoint? {
    let p = s.split(separator: ",").compactMap { Double($0) }
    return p.count == 2 ? WalkPoint(lat: p[0], lon: p[1]) : nil
}
if args.count == 3, args[2] == "parking", let place = point(args[1]) {
    let r = try await StreetParking.find(near: place, source: FolderTileSource(root: URL(fileURLWithPath: args[0])))
    print("data \(r.hasData), \(r.options.count) streets, \(r.barred.count) pieces marked no parking, table \(CurbTable.bundled.count) ways")
    for o in r.options {
        print("\(Int(o.distance_m)) m  \(o.name.isEmpty ? "(unnamed)" : o.name)  \(o.evidence)  \(o.notes)  \(o.spot.lat),\(o.spot.lon)  \(o.lines.count) stretches")
    }
    exit(0)
}
guard args.count == 3, let from = point(args[1]), let to = point(args[2]) else {
    print("usage: lowbridge-walk <tiles folder> <lat,lon> <lat,lon>")
    exit(2)
}
let router = WalkRouter(source: FolderTileSource(root: URL(fileURLWithPath: args[0])))
do {
    let t0 = Date()
    let r = try await router.route(from: from, to: to)
    print("\(WalkRoute.distanceText(r.distance_m)), \(Int((r.duration_s / 60).rounded())) min, \(r.crossings) crossings, stairs \(r.hasStairs), \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    for s in r.steps { print(String(format: "%7.0f m  ", s.at_m) + s.instruction) }
    for n in r.notes { print("note \(Int(n.from_m))-\(Int(n.to_m)) m: \(n.text)") }
    print("geojson {\"type\":\"LineString\",\"coordinates\":[\(r.coordinates.map { "[\($0.lon),\($0.lat)]" }.joined(separator: ","))]}")
} catch {
    print("no route: \(error)")
    exit(1)
}
