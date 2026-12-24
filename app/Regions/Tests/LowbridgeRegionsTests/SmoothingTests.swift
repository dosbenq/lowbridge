import Foundation
import XCTest
@testable import LowbridgeRegions

// Synthetic vector tiles, built and read back here.

private func varint(_ v: UInt64) -> [UInt8] { var v = v, o: [UInt8] = []; repeat { var b = UInt8(v & 0x7f); v >>= 7; if v > 0 { b |= 0x80 }; o.append(b) } while v > 0; return o }
private func number(_ n: Int, _ v: UInt64) -> [UInt8] { varint(UInt64(n << 3)) + varint(v) }
private func bytes(_ n: Int, _ b: [UInt8]) -> [UInt8] { varint(UInt64(n << 3 | 2)) + varint(UInt64(b.count)) + b }
private func zig(_ v: Int) -> [UInt8] { varint(UInt64(bitPattern: Int64((v << 1) ^ (v >> 63)))) }

private typealias P = [Int]  // x, y

private func geometry(_ parts: [[P]]) -> [UInt8] {
    var out: [UInt8] = [], at = [0, 0]
    func put(_ p: P) { out += zig(p[0] - at[0]) + zig(p[1] - at[1]); at = p }
    for part in parts {
        out += varint(9); put(part[0])
        out += varint(UInt64((part.count - 1) << 3 | 2))
        for p in part.dropFirst() { put(p) }
    }
    return out
}
private func line(_ parts: [P]...) -> [UInt8] {
    number(1, 7) + bytes(2, [0, 0]) + number(3, 2) + bytes(4, geometry(parts))
}
private func layer(_ name: String, _ features: [[UInt8]], extent: Int? = 4096) -> [UInt8] {
    var l = number(15, 2) + bytes(1, Array(name.utf8))
    for f in features { l += bytes(2, f) }
    l += bytes(3, Array("kind".utf8)) + bytes(4, bytes(1, Array("minor_road".utf8)))
    if let extent { l += number(5, UInt64(extent)) }
    return bytes(3, l)
}

private struct Read {
    struct F { var number: Int, value: UInt64, payload: [UInt8], raw: [UInt8] }
    static func fields(_ b: [UInt8]) -> [F] {
        var p = 0, out: [F] = []
        func next() -> UInt64 { var v: UInt64 = 0, s: UInt64 = 0; while true { let c = b[p]; p += 1; v |= UInt64(c & 0x7f) << s; if c < 0x80 { return v }; s += 7 } }
        while p < b.count {
            let start = p, tag = next()
            var value: UInt64 = 0, payload: [UInt8] = []
            if tag & 7 == 0 { value = next() } else { let n = Int(next()); payload = Array(b[p..<p + n]); p += n }
            out.append(F(number: Int(tag >> 3), value: value, payload: payload, raw: Array(b[start..<p])))
        }
        return out
    }
    var extent: Int
    var lines: [[[P]]]  // feature, part, point
    var otherFields: [[UInt8]]  // the roads layer's fields that are neither features nor extent

    init(_ tile: Data) {
        let roads = Read.fields([UInt8](tile)).first { f in f.number == 3 && Read.fields(f.payload).contains { $0.number == 1 && $0.payload == Array("roads".utf8) } }!
        let top = Read.fields(roads.payload)
        extent = top.first { $0.number == 5 }.map { Int($0.value) } ?? 4096
        otherFields = top.filter { $0.number != 2 && $0.number != 5 }.map(\.raw)
        lines = top.filter { $0.number == 2 }.map { f in
            let g = Read.fields(f.payload).first { $0.number == 4 }!.payload
            var p = 0, v: [Int] = []
            while p < g.count { var x: UInt64 = 0, s: UInt64 = 0; while true { let c = g[p]; p += 1; x |= UInt64(c & 0x7f) << s; if c < 0x80 { break }; s += 7 }; v.append(Int(x)) }
            var i = 0, at = [0, 0], parts: [[P]] = []
            func point() -> P { at = [at[0] + (v[i] >> 1 ^ -(v[i] & 1)), at[1] + (v[i + 1] >> 1 ^ -(v[i + 1] & 1))]; i += 2; return at }
            while i < v.count {
                i += 1
                var part = [point()]
                let n = v[i] >> 3; i += 1
                for _ in 0..<n { part.append(point()) }
                parts.append(part)
            }
            return parts
        }
    }
}

/// 4096 units of 0.5 m: the 12 m trim is 24 units.
private let metres = 2048.0
private func smooth(_ tile: [UInt8]) -> Data { RoadSmoothing.smooth(tile: Data(tile), metresPerTile: metres) }

/// From (1000,1000) east 400 units to (1400,1000), then on at `degrees` to the right.
private func bend(_ degrees: Double) -> [P] {
    [[1000, 1000], [1400, 1000], [1400 + Int((400 * cos(degrees * .pi / 180)).rounded()), 1000 + Int((400 * sin(degrees * .pi / 180)).rounded())]]
}

final class RoadSmoothingTests: XCTestCase {
    func testModerateBendIsRoundedAtTwiceTheExtent() {
        let out = Read(smooth(layer("roads", [line(bend(45))])))
        XCTAssertEqual(out.extent, 8192)
        let l = out.lines[0][0]
        XCTAssertGreaterThan(l.count, 5)
        XCTAssertEqual(l.first, [2000, 2000])
        XCTAssertEqual(l.last, bend(45)[2].map { $0 * 2 })
        XCTAssertFalse(l.contains([2800, 2000]), "the corner itself is cut")
        XCTAssertEqual(l[1], [2800 - 48, 2000], "the curve starts 12 m before the corner")
        // No step turns by more than a third of the bend.
        for i in 1..<l.count - 1 {
            let a = atan2(Double(l[i][1] - l[i - 1][1]), Double(l[i][0] - l[i - 1][0])), b = atan2(Double(l[i + 1][1] - l[i][1]), Double(l[i + 1][0] - l[i][0]))
            XCTAssertLessThan(abs(b - a), 15 * .pi / 180)
        }
    }

    func testShortSegmentsAreTrimmedByAtMost45Percent() {
        let l = Read(smooth(layer("roads", [line([[1000, 1000], [1020, 1000], [1040, 1014]])]))).lines[0][0]
        XCTAssertEqual(l[1], [2040 - 18, 2000])
    }

    func testSharpCornersStraightJoinsAndEndsAreUnchanged() {
        for degrees in [0.0, 3, 80, 90, 135] {
            let tile = layer("roads", [line(bend(degrees))])
            XCTAssertEqual(smooth(tile), Data(tile), "\(degrees)")
        }
    }

    func testJunctionVerticesDoNotMove() {
        // Two roads through (1400,1000), one of them bending there; and one more bend that is free.
        let through = line([[1000, 1000], [1400, 1000], [1700, 1200], [2100, 1300]])
        let side = line([[1400, 600], [1400, 1000]])
        let crossing = line([[1000, 2000], [1400, 2000], [1700, 2200]])
        let sharing = line([[1400, 1600], [1400, 2000], [1400, 2400]])
        let out = Read(smooth(layer("roads", [through, side, crossing, sharing])))
        XCTAssertTrue(out.lines[0][0].contains([2800, 2000]))
        XCTAssertFalse(out.lines[0][0].contains([3400, 2400]), "the free bend is still rounded")
        XCTAssertEqual(out.lines[1][0], [[2800, 1200], [2800, 2000]])
        XCTAssertEqual(out.lines[2][0], [[2000, 4000], [2800, 4000], [3400, 4400]])
        XCTAssertEqual(out.lines[3][0], [[2800, 3200], [2800, 4000], [2800, 4800]])
    }

    func testCurveStopsShortOfARoadEndingBetweenVertices() {
        // The side road ends 8 units before the bend, on a segment with no vertex there.
        let out = Read(smooth(layer("roads", [line(bend(45)), line([[1392, 600], [1392, 1000]])])))
        XCTAssertEqual(out.lines[0][0][1], [2784, 2000])
        XCTAssertEqual(out.lines[1][0], [[2784, 1200], [2784, 2000]])
    }

    func testTileEdgeAndBufferPointsDoNotMove() {
        let buffer = line([[4000, 100], [4150, 100], [4200, 150]])
        let edge = line([[3900, 500], [4096, 500], [4200, 560]])
        let inside = line(bend(30))
        let out = Read(smooth(layer("roads", [buffer, edge, inside])))
        XCTAssertEqual(out.lines[0][0], [[8000, 200], [8300, 200], [8400, 300]])
        XCTAssertEqual(out.lines[1][0], [[7800, 1000], [8192, 1000], [8400, 1120]])
        // A bend 6 units inside the edge is rounded only as far as the edge.
        let near = Read(smooth(layer("roads", [line([[3900, 500], [4090, 500], [4200, 560]])]))).lines[0][0]
        XCTAssertGreaterThan(near.count, 3)
        for p in near.dropFirst().dropLast() { XCTAssertLessThanOrEqual(p[0], 8192) }
    }

    func testMultiPartLinesKeepEveryEnd() {
        let out = Read(smooth(layer("roads", [line(bend(30), [[2000, 2000], [2200, 2000], [2400, 2100]])])))
        XCTAssertEqual(out.lines[0].count, 2)
        XCTAssertEqual(out.lines[0][1].first, [4000, 4000])
        XCTAssertEqual(out.lines[0][1].last, [4800, 4200])
    }

    func testEverythingElseIsByteIdentical() {
        let water = layer("water", [line(bend(45))])
        let places = layer("places", [number(3, 1) + bytes(4, varint(9) + zig(5) + zig(5))])
        let unknown = number(99, 5) + bytes(100, [1, 2, 3])
        let roads = layer("roads", [line(bend(45))])
        let out = [UInt8](smooth(water + roads + unknown + places))
        let fields = Read.fields(out)
        XCTAssertEqual(fields.count, 5)
        XCTAssertEqual(fields[0].raw, water)
        XCTAssertNotEqual(fields[1].raw, roads)
        XCTAssertEqual(fields[2].raw + fields[3].raw, unknown)
        XCTAssertEqual(fields[4].raw, places)
        XCTAssertEqual(Read(Data(out)).otherFields, Read(Data(roads)).otherFields)
        // The feature's id, tags and type survive too.
        let feature = Read.fields(Read.fields(fields[1].payload).first { $0.number == 2 }!.payload)
        XCTAssertEqual(feature.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(feature.prefix(3).flatMap(\.raw), number(1, 7) + bytes(2, [0, 0]) + number(3, 2))
    }

    func testPointsInTheRoadsLayerScaleWithIt() {
        let point = number(3, 1) + bytes(4, varint(9) + zig(100) + zig(-20))
        let out = [UInt8](smooth(layer("roads", [line(bend(45)), point])))
        let features = Read.fields(Read.fields(out)[0].payload).filter { $0.number == 2 }
        XCTAssertEqual(Read.fields(features[1].payload)[1].payload, varint(9) + zig(200) + zig(-40))
    }

    func testMissingExtentIsAdded() {
        XCTAssertEqual(Read(smooth(layer("roads", [line(bend(45))], extent: nil))).extent, 8192)
    }

    func testMalformedInputIsUnchanged() {
        let good = layer("water", [line(bend(45))]) + layer("roads", [line(bend(45))])
        XCTAssertNotEqual(smooth(good), Data(good))
        let badCommand = number(3, 2) + bytes(4, varint(9) + zig(1) + zig(1) + varint(800) + zig(1))
        let closedLine = number(3, 2) + bytes(4, geometry([bend(45)]) + varint(15))
        for bad in [Array(good.dropLast(3)), good + [0xff], good + [0x1a, 0x7f], layer("roads", [line(bend(45)), badCommand]),
                    layer("roads", [line(bend(45)), closedLine]), [0x1f, 0x8b, 8, 0], Array("not a tile".utf8), []] {
            XCTAssertEqual(smooth(bad), Data(bad))
        }
    }

    func testNothingBelowZoom13() {
        let tile = Data(layer("roads", [line(bend(45))]))
        XCTAssertEqual(RoadSmoothing.smooth(tile: tile, z: 12, y: 1295), tile)
        XCTAssertNotEqual(RoadSmoothing.smooth(tile: tile, z: 14, y: 5183), tile)
    }
}

final class RouteSmoothingTests: XCTestCase {
    private let lat0 = 54.775, lon0 = -1.575
    private var east: Double { 111_195 * cos(lat0 * .pi / 180) }
    private func at(_ x: Double, _ y: Double) -> RouteSmoothing.Point { (lat0 + y / 111_195, lon0 + x / east) }
    private func xy(_ p: RouteSmoothing.Point) -> (x: Double, y: Double) { ((p.lon - lon0) * east, (p.lat - lat0) * 111_195) }

    func testRightAngleBecomesAnArcNineMetresOut() {
        let r = RouteSmoothing.roundCorners([at(0, 0), at(100, 0), at(100, 100)])
        XCTAssertGreaterThan(r.line.count, 8)
        XCTAssertEqual(r.line.first!.lon, lon0)
        XCTAssertEqual(r.line.last!.lat, at(100, 100).lat)
        XCTAssertEqual(xy(r.line[1]).x, 91, accuracy: 0.05)
        XCTAssertEqual(xy(r.line[r.line.count - 2]).y, 9, accuracy: 0.05)
        for p in r.line.dropFirst().dropLast() { XCTAssertEqual(hypot(xy(p).x - 91, xy(p).y - 9), 9, accuracy: 0.05) }
        XCTAssertEqual(r.at[0], 0)
        XCTAssertEqual(r.at[2], r.line.count - 1)
        XCTAssertEqual(hypot(xy(r.line[r.at[1]]).x - 100, xy(r.line[r.at[1]]).y), 9 * (2.0.squareRoot() - 1), accuracy: 0.05)
    }

    func testShortSegmentsAndRepeatedPoints() {
        let r = RouteSmoothing.roundCorners([at(0, 0), at(10, 0), at(10, 0), at(10, 10), at(10, 10)])
        XCTAssertGreaterThan(r.line.count, 3, "the repeated point does not hide the corner")
        XCTAssertEqual(xy(r.line[1]).x, 5.5, accuracy: 0.05)
        XCTAssertEqual(r.at.count, 5)
        XCTAssertEqual(r.at[1], r.at[2])
        XCTAssertEqual(r.at[4], r.line.count - 1)
        XCTAssertEqual(r.line.last!.lat, at(10, 10).lat)
    }

    func testUTurnsStraightLinesAndShortInputsAreUnchanged() {
        for line in [[at(0, 0), at(100, 0), at(0, 5)], [at(0, 0), at(50, 0), at(100, 0)], [at(0, 0), at(1, 1)], [at(0, 0)], []] {
            let r = RouteSmoothing.roundCorners(line)
            XCTAssertEqual(r.line.map(\.lat), line.map(\.lat))
            XCTAssertEqual(r.line.map(\.lon), line.map(\.lon))
            XCTAssertEqual(r.at, Array(line.indices))
        }
    }
}
