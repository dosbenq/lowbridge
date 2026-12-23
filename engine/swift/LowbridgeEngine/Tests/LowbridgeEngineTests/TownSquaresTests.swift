import Foundation
import XCTest
@testable import LowbridgeEngine

/// The table of towns that ships with the highway skeleton (Cells/TownSquares.swift, #365), on the Durham cells.
final class TownSquaresTests: XCTestCase {
    static let store = try! CellStore(root: CellTests.root), towns = try! TownSquares(cells: store)

    /// It says what the engine says on the whole graph, and never town where the engine says country: the bound would then leave out a best road.
    func testItAgreesWithTheEngineOnTheWholeGraph() {
        let g = CellTests.whole.graph, m = IntersectionModel(g, IntersectionParams())
        var town = 0, country = 0, missing = 0
        for u in 0..<g.nodeCount { for e in g.outEdges(u) {
            switch (m.density(e) >= Self.towns.density, Self.towns.contains(g.coord(node: u))) {
            case (true, true): town += 1
            case (false, false): country += 1
            case (true, false): missing += 1
            case (false, true): XCTFail("edge \(e) is no town for the engine")
            }
        } }
        XCTAssertGreaterThan(town, 1000); XCTAssertGreaterThan(country, 100)
        XCTAssertLessThan(missing, (town + country) / 100)
    }

    func testItReadsBackWithTheSkeletonAndVersion1HasNone() throws {
        let sk = try CellSkeleton(cells: Self.store), d = sk.encoded(), back = try CellSkeleton(data: d)
        XCTAssertEqual(back.towns?.squares, Self.towns.squares); XCTAssertEqual(back.towns?.density, 15)
        XCTAssertEqual(back.town, sk.town); XCTAssertTrue(sk.town.contains { $0 > 200 })
        for cut in [1, 3, 10] { XCTAssertThrowsError(try CellSkeleton(data: d.dropLast(cut)), "cut by \(cut)") }
        // the same file as version 1: up to the bits
        var old = d.prefix(d.count - sk.edgeCount - Self.towns.encoded().count)
        old[old.startIndex + 4] = 1
        let v1 = try CellSkeleton(data: old)
        XCTAssertNil(v1.towns); XCTAssertEqual(v1.ds, sk.ds); XCTAssertEqual(v1.town, [UInt8](repeating: 0, count: sk.edgeCount))
    }

    /// Highways alone, as the middle of a long trip has them: with the table the bound knows their towns, and charges no road more than with every road loaded.
    func testHighwaysAloneKnowTheirTowns() throws {
        let all = Self.store.index.allRows.filter { $0.level != "mid" }.sorted { $0.key < $1.key }.map { try! Self.store.cell($0.level, $0.x, $0.y)! }
        let hw = all.filter { $0.level == "hw" }, floor = SearchFloor()
        let bare = try BoundGraph(hw, avoid: Avoid(), floor: floor), known = try BoundGraph(hw, avoid: Avoid(), floor: floor, towns: Self.towns)
        func byWay(_ g: BoundGraph, _ files: [CellFile]) throws -> [UInt64: UInt32] {  // the most any piece of a way costs
            var out: [UInt64: UInt32] = [:], ways: [UInt64] = []
            for c in g.cells { ways += try files.first { ($0.level == "local") == c.local && $0.x == c.key.x && $0.y == c.key.y }!.array("e_way", as: UInt64.self) }
            for e in g.w.indices { out[ways[e]] = max(out[ways[e]] ?? 0, g.w[e]) }
            return out
        }
        let a = bare.w.reduce(0) { $0 + UInt64($1) }, b = known.w.reduce(0) { $0 + UInt64($1) }
        XCTAssertGreaterThan(b, a, "Durham is a town")
        let whole = try BoundGraph(all.filter { $0.level == "local" }, avoid: Avoid(), floor: floor), most = try byWay(whole, all)
        for (way, w) in try byWay(known, all) { if let m = most[way] { XCTAssertLessThanOrEqual(w, m + 1, "way \(way)") } }
        // a table made for a looser rule is not used for a stricter one
        var p = IntersectionParams(); p.urban_junctions_per_km2 = 20
        let strict = SearchFloor(p)
        XCTAssertEqual(try BoundGraph(hw, avoid: Avoid(), floor: strict, towns: Self.towns).w, try BoundGraph(hw, avoid: Avoid(), floor: strict).w)
    }
}
