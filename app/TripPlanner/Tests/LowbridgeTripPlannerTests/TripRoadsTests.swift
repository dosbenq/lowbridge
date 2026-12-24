import Foundation
import XCTest
import LowbridgeEngine
@testable import LowbridgeTripPlanner

/// Voice and typed trips outside an installed region: the solver on graph cells (the engine's Durham cell fixture).
final class TripRoadsTests: XCTestCase {
    static let cells = Fixture.root.appending(path: "engine/swift/LowbridgeEngine/Tests/LowbridgeEngineTests/Cells")

    func cellRoads() throws -> RegionOrCellRoads {
        let router = CellRouter(store: try CellStore(root: Self.cells))
        return RegionOrCellRoads(region: nil, inRegion: { _ in false }, cells: { router.tripAnswer($0) })
    }

    let gasThenHome = TripRequest(destination: TripPlace(query: "home", kind: .place), stops: [TripStop(kind: .category, query: "fuel")])

    func testAPlanFromGraphCellsMatchesTheRegionGraph() throws {
        let fromCells = try TripSolver(roads: try cellRoads(), index: Fixture.index()).solve(gasThenHome, context: Fixture.context())
        let fromRegion = try Fixture.solver().solve(gasThenHome, context: Fixture.context())
        XCTAssertNotNil(fromCells.route_request, "\(fromCells.conflicts)")
        XCTAssertEqual(fromCells.destination?.name, fromRegion.destination?.name)
        XCTAssertEqual(fromCells.stops.map(\.place.name), fromRegion.stops.map(\.place.name))
        XCTAssertEqual(fromCells.total?.minutes, fromRegion.total?.minutes)
    }

    func testTheRegionGraphAnswersInsideItsBoxAndCellsOutside() throws {
        var asked = 0
        let inside = RegionOrCellRoads(region: Fixture.engine, inRegion: { _ in true }, cells: { _ in asked += 1; return .none(code: "offline", message: "cells") })
        let r = RouteRequest(origin: Fixture.here, destination: EngineCoordinate(lat: Fixture.home.lat, lon: Fixture.home.lon))
        XCTAssertNotNil(inside.answer(r).route)
        XCTAssertEqual(asked, 0)
        let outside = RegionOrCellRoads(region: Fixture.engine, inRegion: { _ in false }, cells: { _ in asked += 1; return .none(code: "offline", message: "cells") })
        XCTAssertNil(outside.answer(r).route)
        XCTAssertEqual(asked, 1)
    }

    func testANamedTownIsThatTownNotAPlaceNearbyWithItsName() throws {
        var ctx = Fixture.context()
        ctx.towns["memphis"] = KnownTown(name: "Memphis", state: "TN", lat: Fixture.home.lat, lon: Fixture.home.lon)
        let plan = try Fixture.solver().solve(TripRequest(destination: TripPlace(query: "Memphis")), context: ctx)
        XCTAssertEqual(plan.destination?.name, "Memphis", "\(plan.conflicts)")
        XCTAssertEqual(plan.destination?.context, "TN")
    }

    func testNoRoadsSaysWhyOnThePlan() throws {
        let offline = RegionOrCellRoads(region: nil, inRegion: { _ in false },
                                        cells: { _ in .none(code: "offline", message: "the roads for this trip could not be downloaded") })
        let plan = try TripSolver(roads: offline, index: Fixture.index()).solve(gasThenHome, context: Fixture.context())
        XCTAssertEqual(plan.status, .needs_input)
        XCTAssertEqual(plan.conflicts.map(\.message), ["No route: the roads for this trip could not be downloaded"])
    }
}
