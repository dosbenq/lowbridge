import Foundation
import XCTest
@testable import LowbridgeEngine

final class ManeuverTests: XCTestCase {
    func route(_ f: Fixture, _ o: (Double, Double), _ d: (Double, Double), _ name: String = #function) throws -> Route {
        let p = tmpPath(name); try f.write(p)
        let r = try Engine(graphPath: p).route(RouteRequest(origin: Coordinate(lat: o.0, lon: o.1), destination: Coordinate(lat: d.0, lon: d.1)))
        return try XCTUnwrap(r.route, "\(String(describing: r.error))")
    }

    // OSM node 110227767. The last and first segments are just 3–4 m long and nearly tangent.
    func testRoundedLeftOntoWissahickon() throws {
        var f = Fixture()
        f.nodes = [(40.0474099, -75.2066487), (40.0470925, -75.2069462),
                   (40.0468155, -75.2067005), (40.0468650, -75.2073214)]
        f.road(0, 1, 440, name: "West Allens Lane", shape: [(40.0471485, -75.2069173), (40.0471227, -75.2069369)])
        f.road(1, 2, 385, name: "Wissahickon Avenue", shape: [(40.0470572, -75.2069494), (40.0470251, -75.2069380), (40.0469935, -75.2069124)])
        // No other arm, no choice to make.
        XCTAssertEqual(try route(f, f.nodes[0], f.nodes[2], "roundedBend").maneuvers[1].type, "continue")
        f.road(1, 3, 410, name: "West Allens Lane", shape: [(40.0470850, -75.2069850), (40.0470703, -75.2070177),
                                                          (40.0470480, -75.2070582), (40.0470125, -75.2071092)])
        let m = try route(f, f.nodes[0], f.nodes[2]).maneuvers[1]
        XCTAssertEqual(m.type, "turn")
        XCTAssertEqual(m.modifier, "left")
        XCTAssertEqual(m.instruction, "Turn left onto Wissahickon Avenue")
        XCTAssertEqual(m.bearing_before_deg, 216, accuracy: 1)
        XCTAssertEqual(m.bearing_after_deg, 146, accuracy: 1)
        XCTAssertEqual(m.geometry_index, 3)
    }

    func testGentleBendAtNameChangeStaysStraight() throws {
        var f = Fixture()
        f.nodes = [(36, -79.001), (36, -79), (36.0004, -78.999), (35.9998, -78.999)]
        f.road(0, 1, 900, name: "Main Street")
        f.road(1, 2, 950, name: "Oak Street", shape: [(36, -78.99995)])
        f.road(1, 3, 950, name: "Main Street", shape: [(35.99995, -78.99998)])
        XCTAssertEqual(try route(f, f.nodes[0], f.nodes[2]).maneuvers[1].type, "continue")
    }

    func testRefFormatting() {
        XCTAssertEqual(formatRef("I 40"), "I-40")
        XCTAssertEqual(formatRef(" US 70 Business West"), "US-70 Business W")
        XCTAssertEqual(formatRef("I-40 East"), "I-40 E")
        XCTAssertEqual(signRefs("I 540 East;NC 540 West"), ["I-540 E", "NC-540 W"])
        XCTAssertEqual(signList("Apex; Holly Springs"), "Apex / Holly Springs")
    }

    /// NAV-6: a sign over a split lists both directions of a road; the instruction names the one the route takes.
    func testSignDirectionsAndExitRefs() {
        let both = ["I-105 E", "I-105 W", "US-101 S"]
        XCTAssertEqual(chooseDirections(both, prefer: ["Merge onto I-105 W", "I-105 W"]), ["I-105 W", "US-101 S"])
        XCTAssertEqual(chooseDirections(both, prefer: []), ["I-105", "US-101 S"])  // not known: the road once, no direction
        XCTAssertEqual(firstExitRef("1E;1"), "1E")
        XCTAssertEqual(firstExitRef("22A-E"), "22A-E")
    }

    /// North up Oak Avenue into Cross Street, left (west). `ahead`: what else there is north of the junction.
    enum Ahead { case nothing, road, oneWayTowardsUs, staggered }
    func leftTurn(_ ahead: Ahead, right: Bool = true, cls: UInt8 = 6, name: String = "Oak Avenue") throws -> String {
        var f = Fixture()
        f.nodes = [(35.899, -78.900), (35.900, -78.900), (35.900, -78.901), (35.900, -78.899), (35.901, -78.900), (35.900, -78.8998), (35.901, -78.8998)]
        f.edge(0, 1, 1110, name: name, roadClass: cls); f.edge(1, 0, 1110, name: name, roadClass: cls)
        f.road(1, 2, 900, name: "Cross Street")
        if right && ahead != .staggered { f.road(1, 3, 900, name: "Cross Street") }
        switch ahead {
        case .nothing: break
        case .road: f.road(1, 4, 1110, name: "Oak Avenue")
        case .oneWayTowardsUs: f.edge(4, 1, 1110, name: "Oak Avenue", flags: 1 << 10)
        case .staggered:  // the crossroad goes 18 m east, then Oak Avenue carries on north
            f.road(1, 5, 180, name: "Cross Street"); f.road(5, 3, 720, name: "Cross Street"); f.road(5, 6, 1110, name: "Oak Avenue")
        }
        let r = try route(f, (35.8995, -78.900), (35.900, -78.9006), "tee\(ahead)\(right)\(cls)\(name.count)")
        return r.maneuvers[1].instruction
    }

    func testEndOfRoad() throws {
        XCTAssertEqual(try leftTurn(.nothing), "At the end of the road, turn left onto Cross Street")
        XCTAssertEqual(try leftTurn(.road), "Turn left onto Cross Street")
        XCTAssertEqual(try leftTurn(.oneWayTowardsUs), "Turn left onto Cross Street")  // no edge goes on, but the road does
        XCTAssertEqual(try leftTurn(.staggered), "Turn left onto Cross Street")
        XCTAssertEqual(try leftTurn(.nothing, right: false), "Turn left onto Cross Street")  // a bend, not a T
        XCTAssertEqual(try leftTurn(.nothing, cls: 8), "Turn left onto Cross Street")  // a service road
        XCTAssertEqual(try leftTurn(.nothing, name: ""), "Turn left onto Cross Street")  // an unnamed road
    }

    /// In a graph joined from cells a road may be missing: at a node marked so, and near a cell that is not loaded.
    func testPartlyLoadedMayMiss() {
        let at = (lat: 35.9, lon: -78.9), z = 10, home = cellTile(lat: at.lat, lon: at.lon, zoom: z)
        var tiles: Set<CellTile> = []
        for x in -1...1 { for y in -1...1 { tiles.insert(CellTile(home.x + x, home.y + y)) } }
        var p = PartlyLoaded(localNodes: 10, frontier: [3], cut: [], tiles: tiles, zoom: z)
        XCTAssertFalse(p.mayMiss(1, at))
        XCTAssertTrue(p.mayMiss(3, at))   // a road leaves towards a cell that is not loaded
        XCTAssertTrue(p.mayMiss(11, at))  // known from the highway level only
        p.tiles = []
        XCTAssertTrue(p.mayMiss(1, at))
    }

    /// Both arms of a fork carry the junction's exit number: it is said only for the arm whose sign tells them apart.
    func testForkExitNumberOnlyWhereItNamesTheArm() throws {
        func fork(taken: String, other: String, otherExit: String = "7") throws -> String {
            var f = Fixture(); f.signs = true
            f.nodes = [(35.900, -78.900), (35.900, -78.895), (35.900, -78.890), (35.901, -78.885), (35.899, -78.885)]
            f.edges.append(FxEdge(u: 0, v: 1, w: 30_000, lenDm: 4_500, flags: 1 << 10, roadClass: 0, ref: "I 40"))
            f.edges.append(FxEdge(u: 1, v: 2, w: 20_000, lenDm: 4_500, flags: EdgeFlag.link | 1 << 10, roadClass: 0, exitRef: "6"))
            f.edges.append(FxEdge(u: 2, v: 3, w: 20_000, lenDm: 4_600, flags: EdgeFlag.link | 1 << 10, roadClass: 0, dest: taken, exitRef: "7"))
            f.edges.append(FxEdge(u: 2, v: 4, w: 20_000, lenDm: 4_600, flags: EdgeFlag.link | 1 << 10, roadClass: 0, dest: other, exitRef: otherExit))
            f.edges.append(FxEdge(u: 0, v: 2, w: 900_000, lenDm: 9_000, flags: 1 << 10, roadClass: 0, ref: "I 40"))  // not used; keeps the ramps a fork
            let r = try route(f, (35.900, -78.899), (35.90095, -78.88525), "fork\(taken)\(other)\(otherExit)")
            return try XCTUnwrap(r.maneuvers.first { $0.type == "fork" }).instruction
        }
        XCTAssertEqual(try fork(taken: "", other: ""), "Keep left at the fork")
        XCTAssertEqual(try fork(taken: "Raleigh", other: ""), "Keep left at the fork to take exit 7 toward Raleigh")
        XCTAssertEqual(try fork(taken: "", other: "Cary"), "Keep left at the fork")
        XCTAssertEqual(try fork(taken: "Raleigh", other: "Cary"), "Keep left at the fork toward Raleigh")
        XCTAssertEqual(try fork(taken: "", other: "", otherExit: ""), "Keep left at the fork to take exit 7")
    }

    func testSameButDirection() {
        XCTAssertTrue(sameButDirection("West Carver Street", "East Carver Street"))
        XCTAssertTrue(sameButDirection("North Main Street", "Main Street"))
        XCTAssertFalse(sameButDirection("North Street", "South Street"))
        XCTAssertFalse(sameButDirection("Carver Street", "Main Street"))
        XCTAssertFalse(sameButDirection("NC-147 N", "NC-147 S"))
        XCTAssertTrue(sameButDirection("Broadway", "North Broadway"))
        XCTAssertTrue(sameButDirection("North Broadway", "Broadway"))
        XCTAssertFalse(sameButDirection("North Broadway", "South Broadway"))
        XCTAssertFalse(sameButDirection("North Street", "Street"))
        XCTAssertFalse(sameButDirection("Avenue", "West Avenue"))
        XCTAssertFalse(sameButDirection("", "North"))
    }

    /// Due east along nodes 0-1-2-3, one one-way edge each; returns the instructions.
    func straightOn(_ roads: [(name: String, ref: String)], _ name: String) throws -> [String] {
        var f = Fixture()
        f.nodes = (0...roads.count).map { (35.900, -78.900 + Double($0) * 0.001) }
        for (i, r) in roads.enumerated() { f.edges.append(FxEdge(u: i, v: i + 1, w: 9_000, lenDm: 900, flags: 1 << 10, roadClass: 4, name: r.name, ref: r.ref)) }
        return try route(f, (35.900, -78.8998), (35.900, -78.900 + Double(roads.count) * 0.001 - 0.0002), name).maneuvers.map(\.instruction)
    }

    /// A compass word added to the name 90 m on is the same road: one "Continue", not two.
    func testContinueThatOnlyAddsACompassWordFolds() throws {
        XCTAssertEqual(try straightOn([("Spring Street", ""), ("Broadway", ""), ("North Broadway", "")], "broadway"),
                       ["Head east on Spring Street", "Continue onto Broadway", "Destination ahead"])
        XCTAssertEqual(try straightOn([("Street", ""), ("North Street", "")], "street"),
                       ["Head east on Street", "Continue onto North Street", "Destination ahead"])
    }

    func testHistoricRoutesAreNotReadOrShown() throws {
        XCTAssertEqual(withoutHistoric("US 101;US 99 Hist"), "US 101")
        XCTAssertEqual(withoutHistoric("Historic US 66; I 40"), "I 40")
        XCTAssertEqual(withoutHistoric("US 66 Hist."), "")
        XCTAssertEqual(withoutHistoric("US 101; US 99"), "US 101; US 99")
        XCTAssertEqual(try straightOn([("", "US 101;US 99 Hist")], "hist"), ["Head east on US-101", "Destination ahead"])
    }

    /// East on `before`, then at node 1 the route takes a branch `bend` degrees right of straight named `road`;
    /// `straight`: another road
    /// also goes on ahead (a split); else one turns off to the left.
    func branch(before: String, road: String, bend: Double, straight: Bool, ref: String = "") throws -> String {
        var f = Fixture()
        let r = bend * .pi / 180
        f.nodes = [(35.900, -78.900), (35.900, -78.899), (35.900 - 0.0008 * sin(r), -78.899 + 0.001 * cos(r)), straight ? (35.900, -78.898) : (35.901, -78.899)]
        f.edges.append(FxEdge(u: 0, v: 1, w: 9_000, lenDm: 900, flags: 1 << 10, roadClass: 3, name: before, ref: ref))
        f.edges.append(FxEdge(u: 1, v: 2, w: 9_000, lenDm: 900, flags: 1 << 10, roadClass: 3, name: road, ref: ref))
        f.edges.append(FxEdge(u: 1, v: 3, w: 9_000, lenDm: 900, flags: 1 << 10, roadClass: 3, name: "Other Road"))
        return try route(f, (35.900, -78.8995), (35.900 - 0.0006 * sin(r), -78.899 + 0.00075 * cos(r)),
                         "branch\(before)\(road)\(Int(bend))\(straight)\(ref)").maneuvers[1].instruction
    }

    /// Main Street runs east and splits round an island; the two ways meet again 100 m on, or (`rejoin` false) do not.
    func testIslandSplitIsSilent() throws {
        func kinds(rejoin: Bool, banned: Bool = false) throws -> [String] {
            var f = Fixture()
            f.nodes = [(35.900, -78.902), (35.900, -78.900), (35.900, -78.8989), (35.900, -78.897), (35.90012, -78.89945), (35.9012, -78.897)]
            f.road(0, 1, 1800, name: "Main Street"); f.road(1, 2, 990, name: "Main Street"); f.road(2, 3, 1710, name: "Main Street")
            f.road(1, 4, 520, name: "Main Street")
            if rejoin { f.road(4, 2, 520, name: "Main Street") } else { f.road(4, 5, 2500, name: "Main Street") }
            if banned { f.restrictions = [[f.edges.count - 4, f.edges.count - 2]] }  // 1 -> 4 -> 2 is not allowed
            return try route(f, (35.900, -78.9015), (35.900, -78.8975), "island\(rejoin)\(banned)").maneuvers.map(\.type)
        }
        XCTAssertEqual(try kinds(rejoin: true), ["depart", "arrive"])
        XCTAssertEqual(try kinds(rejoin: true, banned: true), ["depart", "keep", "arrive"])  // no legal way back: the side matters
        XCTAssertEqual(try kinds(rejoin: false), ["depart", "keep", "arrive"])
    }

    func testSignListingBothWaysGivesNoDirection() {
        func man(_ ref: String) -> Maneuver {
            Maneuver(type: "merge", modifier: "slight_left", location: Coordinate(lat: 0, lon: 0), geometry_index: 0, bearing_before_deg: 0, bearing_after_deg: 0,
                     distance_m: 0, duration_s: 0, street_name: "", ref: ref, destination: "", destination_ref: "", exit_ref: "", roundabout_exit: nil,
                     instruction: "", road: "", distance_before_m: 0, lane_guidance: nil)
        }
        XCTAssertEqual(roadName(man("I 90"), motorway: true, hints: ["I-90 E", "I-90 W"]), "I-90")
        XCTAssertEqual(roadName(man("I 90"), motorway: true, hints: ["I-90 W", "I-90 W"]), "I-90 W")
    }

    func testStayingOnTheRoadSaysSo() throws {
        XCTAssertEqual(try branch(before: "9th Avenue", road: "9th Avenue", bend: 30, straight: true), "Keep right to stay on 9th Avenue")
        XCTAssertEqual(try branch(before: "Arlington Boulevard", road: "Arlington Boulevard", bend: 52, straight: false),
                       "Bear right to stay on Arlington Boulevard")
        XCTAssertEqual(try branch(before: "Main Street", road: "Main Street", bend: 90, straight: true), "Turn right to stay on Main Street")
        XCTAssertEqual(try branch(before: "Main Street", road: "Cross Street", bend: 90, straight: true), "Turn right onto Cross Street")
        XCTAssertEqual(try branch(before: "Main Street", road: "Cross Street", bend: 30, straight: true), "Keep right onto Cross Street")
        // A shared route number under two names: the new name is the news.
        XCTAssertEqual(try branch(before: "Main Street", road: "Cross Street", bend: 90, straight: true, ref: "US 1"), "Turn right onto Cross Street")
    }

    /// "Stay on" needs the road to be one the driver was told about, not only a ref the street driven happens to carry.
    func testCarries() {
        XCTAssertTrue(carries("I-85 / US-15 / US-70", ["I-85", "US-15", "US-70"], "I-85 / US-70"))
        XCTAssertTrue(carries("Briggs Avenue", [], "South Briggs Avenue"))
        XCTAssertTrue(carries("NC-147", ["NC-147"], "NC-147 S"))
        XCTAssertFalse(carries("West Lakewood Avenue", ["West Lakewood Avenue"], "US-15 Business / US-501 Business"))
        XCTAssertFalse(carries("", [], ""))
    }

    /// A roundabout says its exit's sign, like a fork.
    func testRoundaboutSaysTheExitSign() throws {
        func exit(_ road: String, destRef: String = "", dest: String = "") throws -> String {
            var f = Fixture(); f.signs = true
            f.nodes = [(35.9000, -78.9010), (35.9000, -78.9002), (35.9002, -78.9000), (35.9000, -78.8998), (35.9000, -78.8990)]
            let rb = EdgeFlag.roundabout | 1 << 10
            f.edges.append(FxEdge(u: 0, v: 1, w: 7_000, lenDm: 720, name: "Main Street"))
            f.edges.append(FxEdge(u: 1, v: 2, w: 3_000, lenDm: 290, flags: rb))
            f.edges.append(FxEdge(u: 2, v: 3, w: 3_000, lenDm: 290, flags: rb))
            f.edges.append(FxEdge(u: 3, v: 4, w: 7_000, lenDm: 720, flags: 1 << 10, name: road, dest: dest, destRef: destRef))
            let r = try route(f, (35.9000, -78.9006), (35.9000, -78.8994), "rb\(road)\(destRef)\(dest)")
            return try XCTUnwrap(r.maneuvers.first { $0.type == "roundabout" }).instruction
        }
        XCTAssertEqual(try exit("Elm Street"), "At the roundabout, take the 1st exit onto Elm Street")
        XCTAssertEqual(try exit("Elm Street", destRef: "US 31 South", dest: "Indianapolis"),
                       "At the roundabout, take the 1st exit for US-31 S toward Indianapolis")
        XCTAssertEqual(try exit("", destRef: "US 31 South"), "At the roundabout, take the 1st exit for US-31 S")
        XCTAssertEqual(try exit("Elm Street", destRef: "US 31 Historic"), "At the roundabout, take the 1st exit onto Elm Street")
        XCTAssertEqual(try exit("Elm Street", dest: "Downtown"), "At the roundabout, take the 1st exit onto Elm Street toward Downtown")
        XCTAssertEqual(try exit("Elm Street", dest: "Elm Street"), "At the roundabout, take the 1st exit onto Elm Street")
    }

    /// An unsigned ramp that splits before it merges is still named by the road it merges into.
    func testRampNamedByTheMergeItLeadsTo() {
        func m(_ type: String, road: String = "", _ distance: Double) -> Maneuver {
            var x = man(type, "right", road: road); x.distance_m = distance; return x
        }
        XCTAssertEqual(mergeAhead([m("on_ramp", 200), m("fork", 200), m("turn", 100), m("merge", road: "I-40 W", 900)], 0), "I-40 W")
        XCTAssertEqual(mergeAhead([m("on_ramp", 200), m("turn", road: "Elm Street", 100), m("merge", road: "I-40 W", 900)], 0), "")
        XCTAssertEqual(mergeAhead([m("on_ramp", 1600), m("fork", 200), m("merge", road: "I-40 W", 900)], 0), "")
        XCTAssertEqual(mergeAhead([m("on_ramp", 200), m("turn", 100), m("arrive", 0)], 0), "")
    }

    /// An unsigned ramp is "the <road> ramp"; a signed one keeps "for … toward …".
    func testRampWording() {
        XCTAssertEqual(instruction(man("on_ramp", "right"), ahead: "NC-147"), "Turn right onto the NC-147 ramp")
        XCTAssertEqual(instruction(man("on_ramp", "straight", road: "The Parkway")), "Take the Parkway ramp")
        XCTAssertEqual(instruction(man("on_ramp", "slight_left"), ahead: "I-40 W"), "Take the I-40 W ramp on the left")
        XCTAssertEqual(instruction(man("on_ramp", "left")), "Turn left onto the ramp")
        XCTAssertEqual(instruction(man("on_ramp", "right", destinationRef: "I 40 West", destination: "Chapel Hill"), ahead: "I-40 W"),
                       "Turn right onto the ramp for I-40 W toward Chapel Hill")
    }

    /// A fork (a ramp that splits) says it is one; a keep on a road does not.
    func testForkWording() {
        XCTAssertEqual(instruction(man("fork", "slight_left", destinationRef: "I 40 East", destination: "Raleigh")), "Keep left at the fork for I-40 E toward Raleigh")
        XCTAssertEqual(instruction(man("fork", "slight_right", destination: "Raleigh", exit: "4A")), "Keep right at the fork to take exit 4A toward Raleigh")
        XCTAssertEqual(instruction(man("fork", "slight_right", road: "NC-147")), "Keep right at the fork onto NC-147")
        XCTAssertEqual(instruction(man("keep", "slight_left", road: "I-85")), "Keep left onto I-85")
    }

    /// A maneuver with only what the instruction text reads.
    func man(_ type: String, _ mod: String?, road: String = "", destinationRef: String = "", destination: String = "", exit: String = "") -> Maneuver {
        Maneuver(type: type, modifier: mod, location: Coordinate(lat: 0, lon: 0), geometry_index: 0, bearing_before_deg: 0, bearing_after_deg: 0,
                 distance_m: 0, duration_s: 0, street_name: road, ref: "", destination: destination, destination_ref: destinationRef, exit_ref: exit,
                 roundabout_exit: nil, instruction: "", road: road, distance_before_m: 0, lane_guidance: nil)
    }

    /// NAV-6: a route over a toll road says so once, by the road's ref, and says nothing when there is none.
    func testTollRoadWarning() throws {
        var f = Fixture(); f.signs = true
        f.nodes = [(35.90, -78.90), (35.90, -78.89), (35.90, -78.88)]
        var e = FxEdge(u: 0, v: 1, w: 30_000, lenDm: 9_000, flags: 1 << 10 | EdgeFlag.toll, roadClass: 0, ref: "I 294")
        f.edges.append(e); e.u = 1; e.v = 2; f.edges.append(e)
        let r = try route(f, (35.90, -78.895), (35.90, -78.882))
        XCTAssertEqual(r.warnings.filter { $0.code == "toll_road" }.map(\.message), ["This route uses the toll road I-294"])
        var g = Fixture(); g.signs = true
        g.nodes = f.nodes
        var n = FxEdge(u: 0, v: 1, w: 30_000, lenDm: 9_000, flags: 1 << 10, roadClass: 0, ref: "I 40")
        g.edges.append(n); n.u = 1; n.v = 2; g.edges.append(n)
        XCTAssertTrue(try route(g, (35.90, -78.895), (35.90, -78.882)).warnings.filter { $0.code == "toll_road" }.isEmpty)
    }

    /// Motorway with a numbered, signed exit ramp that merges onto a second motorway; staying on is silent.
    func testExitAndMergeWithSigns() throws {
        var f = Fixture(); f.signs = true
        f.nodes = [(35.90, -78.90), (35.90, -78.89), (35.90, -78.88), (35.899, -78.885), (35.897, -78.882), (35.894, -78.879)]
        let fw = FxEdge(u: 0, v: 0, w: 0, flags: 1 << 10, roadClass: 0, ref: "I 40")
        for (u, v) in [(0, 1), (1, 2)] { var e = fw; e.u = u; e.v = v; e.w = 30_000; e.lenDm = 9_000; f.edges.append(e) }
        f.edges.append(FxEdge(u: 1, v: 3, w: 20_000, lenDm: 5_000, flags: EdgeFlag.link | 1 << 10, roadClass: 0,
                              dest: "Durham Freeway", destRef: "I 885 North", exitRef: "279B"))
        f.edges.append(FxEdge(u: 3, v: 4, w: 20_000, lenDm: 3_000, flags: EdgeFlag.link | 1 << 10, roadClass: 0))
        f.edges.append(FxEdge(u: 4, v: 5, w: 30_000, lenDm: 4_000, flags: 1 << 10, roadClass: 0, name: "Durham Freeway", ref: "I 885"))
        let r = try route(f, (35.90, -78.895), (35.8955, -78.8805))
        XCTAssertEqual(r.maneuvers.map(\.instruction), ["Head east on I-40", "Take exit 279B for I-885 N toward Durham Freeway",
                                                        "Merge onto I-885 N", "Destination ahead"])
        let exit = r.maneuvers[1]
        XCTAssertEqual([exit.destination_ref, exit.exit_ref, exit.road], ["I 885 North", "279B", ""])
        XCTAssertEqual(exit.distance_before_m, r.maneuvers[0].distance_m)
        XCTAssertEqual(r.maneuvers.map(\.distance_m).reduce(0, +), r.distance_m, accuracy: 0.2)
        let straight = try route(f, (35.90, -78.895), (35.90, -78.885))
        XCTAssertEqual(straight.maneuvers.map(\.type), ["depart", "arrive"])
    }

    /// Divided road with an 18 m unnamed median crossing: left + left is one U-turn. No LABEL_SIGNS (a v1.0 file).
    func testMedianUTurnCollapses() throws {
        var f = Fixture()
        f.nodes = [(35.900, -78.9000), (35.901, -78.9000), (35.902, -78.9000), (35.902, -78.9002), (35.901, -78.9002), (35.900, -78.9002)]
        for (u, v) in [(0, 1), (1, 2), (3, 4), (4, 5)] { f.edge(u, v, 10_000, name: "Main Street", flags: 1 << 10, roadClass: 2) }
        f.road(1, 4, 180)  // 18 m (lenDm = w)
        let r = try route(f, (35.9005, -78.9000), (35.9005, -78.9002))
        XCTAssertEqual(r.maneuvers.map(\.type), ["depart", "u_turn", "arrive"])
        XCTAssertEqual(r.maneuvers[1].instruction, "Make a U-turn onto Main Street")
        XCTAssertEqual(r.maneuvers[1].destination_ref, "")
        XCTAssertEqual(r.maneuvers.map(\.distance_m).reduce(0, +), r.distance_m, accuracy: 0.2)
    }

    /// Ten Triangle junctions on the real graph (data/lb026, git-ignored; graph v1.1). Expectations: results/m3/LB-026.md.
    func testTriangleJunctions() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH_V11"] ?? root.appendingPathComponent("data/lb026/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no v1.1 NC graph at \(path)")
        let e = try Engine(graphPath: path)
        let cases: [(String, (Double, Double), (Double, Double), [String])] = [
            ("279B", (35.9054469, -78.886967), (35.9017377, -78.8738896),
             ["Take exit 279B for I-885 N toward Durham Freeway", "Merge onto I-885 N"]),
            ("280", (35.900019, -78.8738392), (35.8932582, -78.8607096), ["Take exit 280 toward Davis Drive"]),
            ("259", (36.0547035, -79.123562), (36.059141, -79.1179337),
             ["Take exit 259 for I-85 N toward Durham", "Merge onto I-85 N / NC-86 Truck"]),
            ("273A", (35.9068129, -78.9751439), (35.9144729, -78.9812802), ["Take exit 273A for NC-54 W toward Chapel Hill"]),
            ("273B", (35.9068129, -78.9751439), (35.9081734, -78.9922058),  // extra: the route the first #4 took
             ["Take exit 273B for NC-54 E toward Durham", "Turn left onto Raleigh Road"]),
            ("283", (35.880758, -78.838548), (35.8793612, -78.8250361),
             ["Take exit 283 for I-540 E / NC-540 W", "Keep left at the fork for I-540 E toward Raleigh North"]),
            ("on-ramp", (35.9124394, -78.9830887), (35.9094434, -78.9788324),
             ["Turn left onto the ramp for I-40 E toward Raleigh", "Merge onto I-40 E"]),
            ("roundabout", (35.7863436, -78.6613183), (35.7865628, -78.6618494), ["At the roundabout, take the 2nd exit onto Pullen Road"]),
            ("straight", (35.900019, -78.8738392), (35.8891118, -78.8465363), []),
            ("median left", (35.9688015, -79.061476), (35.969203, -79.0611497), ["Turn left onto NC-86"]),
            ("u-turn", (35.9116257, -78.9342801), (35.910831, -78.9345045), ["Make a U-turn onto Fayetteville Road"]),
        ]
        for (name, o, d, want) in cases {
            var req = RouteRequest(origin: Coordinate(lat: o.0, lon: o.1), destination: Coordinate(lat: d.0, lon: d.1))
            if name == "273B" { req.options = RouteOptions(intersection_costs: false) }  // with turn costs the left turn is avoided: exit 273A and straight on (#198)
            let r = e.route(req)
            let got = r.route?.maneuvers.map(\.instruction) ?? []
            XCTAssertEqual(Array(got.dropFirst().prefix(want.count)), want, name)
            if want.isEmpty || name == "u-turn" { XCTAssertEqual(got.count, want.count + 2, "\(name): \(got)") }
        }
    }
}
