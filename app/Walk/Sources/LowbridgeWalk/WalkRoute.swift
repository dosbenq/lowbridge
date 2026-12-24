import Foundation

/// How the map says a road is crossed. There is no "safe" case: the walker checks every time.
public enum CrossingControl: Int, Comparable, Sendable {
    case unmarked, unknown, marked, signals
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public enum TurnSide: Sendable { case straight, slightLeft, slightRight, left, right, back }

public struct WalkStep: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case depart
        case turn(TurnSide)
        case cross(CrossingControl)
        case stairs
        case arrive
    }
    public var kind: Kind
    public var instruction: String
    public var at_m: Double      // distance along the route where it happens
    public var length_m: Double  // from here to the next step
    public var point: WalkPoint
}

/// Something the walker should look for, on a stretch of the route.
public struct WalkNote: Equatable, Sendable {
    public enum Kind: Sendable { case noSidewalk, unknownSidewalk, crossing, stairs, unlit, gap, quietStreets }
    public var kind: Kind
    public var from_m: Double, to_m: Double
    public var text: String
}

public struct WalkRoute: Equatable, Sendable {
    public var coordinates: [WalkPoint]
    public var distance_m: Double
    public var duration_s: Double
    public var steps: [WalkStep]
    public var notes: [WalkNote]
    public var crossings: Int
    public var hasStairs: Bool

    /// US units, as a walker reads them.
    public static func distanceText(_ m: Double) -> String {
        let ft = m / 0.3048
        if ft < 1_000 { return "\(max(10, Int((ft / 10).rounded()) * 10)) ft" }
        return String(format: "%.1f mi", m / 1_609.344)
    }
}

// MARK: - building

extension WalkRoute {
    private struct Segment {
        var a: WalkPoint, b: WalkPoint
        var way: WalkGraph.Way
        var at_m: Double
        var length_m: Double
        var endNode: Int32?  // the graph node at `b`, nil for the snapped end
    }

    private struct Crossing { var segment: Int; var road: String; var control: CrossingControl; var major: Bool }

    static func build(_ g: WalkGraph, nodes: [Int32], ways: [Int32], start s: WalkGraph.Snap, end t: WalkGraph.Snap,
                      asked: (WalkPoint, WalkPoint), options: WalkOptions) -> WalkRoute {
        var points = [s.point], via = [Int32?](), wayOf: [WalkGraph.Way] = []
        let startWay = g.ways[Int(g.edges[Int(s.edge)].way)], endWay = g.ways[Int(g.edges[Int(t.edge)].way)]
        for (i, n) in nodes.enumerated() {
            points.append(g.points[Int(n)])
            via.append(n)
            wayOf.append(i == 0 ? startWay : g.ways[Int(ways[i - 1])])
        }
        points.append(t.point)
        via.append(nil)
        wayOf.append(nodes.isEmpty ? startWay : endWay)

        var segments: [Segment] = [], at = 0.0
        for i in 0..<wayOf.count {
            let length = metres(points[i], points[i + 1])
            if length < 0.05 {  // the snapped point sat on the node
                if let n = via[i], !segments.isEmpty { segments[segments.count - 1].endNode = n }
                continue
            }
            segments.append(Segment(a: points[i], b: points[i + 1], way: wayOf[i], at_m: at, length_m: length, endNode: via[i]))
            at += length
        }
        let total = at
        var coordinates = segments.map(\.a)
        coordinates.append(segments.last?.b ?? t.point)

        let crossings = roadCrossings(g, segments)
        var seconds = 0.0
        for seg in segments {
            seconds += seg.length_m / (options.speed_mps * WalkRouter.pace(seg.way.kind))
            if let n = seg.endNode { seconds += WalkRouter.wait(g.nodeBits[Int(n)]) }
        }
        let steps = makeSteps(g, segments, crossings, total: total, end: t.point, asked: asked.1)
        let notes = makeNotes(segments, steps, total: total, startGap: metres(asked.0, s.point), endGap: metres(t.point, asked.1))
        return WalkRoute(coordinates: coordinates, distance_m: total, duration_s: seconds, steps: steps, notes: notes,
                         crossings: steps.filter { if case .cross = $0.kind { return true }; return false }.count,
                         hasStairs: segments.contains { $0.way.kind == .steps })
    }

    /// The places the walk gets from one side of a street to the other: at a node of the street, where the way in and the way out lie
    /// on different sides of it. This finds crossings the map draws as footways, crossing nodes, and unmarked side streets alike.
    private static func roadCrossings(_ g: WalkGraph, _ segments: [Segment]) -> [Crossing] {
        var out: [Crossing] = []
        for i in 0..<max(0, segments.count - 1) {
            guard let v = segments[i].endNode else { continue }
            let here = g.points[Int(v)]
            let back = bearing(here, segments[i].a), on = bearing(here, segments[i + 1].b)
            var arms: [(bearing: Double, way: WalkGraph.Way, bits: NodeBits)] = []
            for ei in g.edgesAt(v) {
                let e = g.edges[Int(ei)], o = g.points[Int(g.other(ei, v))]
                let w = g.ways[Int(e.way)]
                guard w.kind.isStreet, w.kind != .service, w.kind != .livingStreet, !w.bits.contains(.minor) else { continue }
                let a = bearing(here, o)
                // Not an arm the walk itself comes or goes along.
                if angle(a, back) < 1 || angle(a, on) < 1 { continue }
                arms.append((a, w, g.nodeBits[Int(v)]))
            }
            // Two arms that carry on into each other: the street being crossed.
            var found: (WalkGraph.Way, Double)?
            for x in 0..<arms.count {
                for y in (x + 1)..<max(x + 1, arms.count) {
                    let spread = angle(arms[x].bearing, arms[y].bearing)
                    if spread < 135 { continue }
                    if between(back, arms[x].bearing, arms[y].bearing) != between(on, arms[x].bearing, arms[y].bearing) {
                        let w = arms[x].way.kind.rawValue >= arms[y].way.kind.rawValue ? arms[x].way : arms[y].way
                        if w.kind.rawValue > (found?.0.kind.rawValue ?? 0) { found = (w, spread) }
                    }
                }
            }
            guard let (road, _) = found else { continue }
            var control = control(g.nodeBits[Int(v)])
            for w in [segments[i].way, segments[i + 1].way] where w.kind == .crossing {
                control = max(control, w.bits.contains(.signals) ? .signals : w.bits.contains(.marked) ? .marked : control)
            }
            out.append(Crossing(segment: i, road: road.name, control: control, major: road.kind.isMajor))
        }
        return out
    }

    private static func control(_ b: NodeBits) -> CrossingControl {
        if b.contains(.signals) { return .signals }
        if b.contains(.marked) { return .marked }
        if b.contains(.unmarked) { return .unmarked }
        return .unknown
    }

    /// What a stretch is called in an instruction.
    private static func label(_ w: WalkGraph.Way) -> String {
        switch w.kind {
        case .sidewalk: return w.name.isEmpty ? "the sidewalk" : "the \(w.name) sidewalk"
        case .crossing: return "the crosswalk"
        case .footway, .pedestrian: return w.name.isEmpty ? "the footpath" : w.name
        case .path, .cycleway, .track: return w.name.isEmpty ? "the path" : w.name
        case .steps: return "the stairs"
        case .service: return w.name.isEmpty ? (w.bits.contains(.minor) ? "the driveway or parking lane" : "the service road") : w.name
        default: return w.name.isEmpty ? "the street" : w.name
        }
    }

    private static func makeSteps(_ g: WalkGraph, _ segments: [Segment], _ crossings: [Crossing], total: Double, end: WalkPoint, asked: WalkPoint) -> [WalkStep] {
        guard let first = segments.first else {
            return [WalkStep(kind: .arrive, instruction: "You have arrived", at_m: 0, length_m: 0, point: end)]
        }
        // Stretches under one name. A stretch of a few metres is a link in the drawing, not something to say.
        var runs: [(from: Int, to: Int, label: String, kind: WayKind, length: Double)] = []
        for (i, s) in segments.enumerated() {
            let l = label(s.way)
            let special = s.way.kind == .steps || s.way.kind == .crossing
            if var last = runs.last, last.label == l, special == (last.kind == .steps || last.kind == .crossing) {
                // The same name, but a sharp turn at a junction is still a turn.
                let turned = angle(heading(segments, upTo: i), heading(segments, from: i)) > 60
                let junction = segments[i - 1].endNode.map { g.edgesAt($0).count > 2 } ?? false
                if !(turned && junction) {
                    last.to = i
                    last.length += s.length_m
                    runs[runs.count - 1] = last
                    continue
                }
            }
            runs.append((i, i, l, s.way.kind, s.length_m))
        }
        var steps = [WalkStep(kind: .depart, instruction: "Head \(compass(heading(segments, from: 0))) on \(label(first.way))", at_m: 0, length_m: 0, point: first.a)]
        var used = Set<Int>()
        for (r, run) in runs.enumerated() {
            let at = segments[run.from].at_m, point = segments[run.from].a
            if run.kind == .crossing {
                // The road crossed is at one of the run's nodes.
                let hit = crossings.enumerated().filter { $0.element.segment >= run.from - 1 && $0.element.segment <= run.to }
                hit.forEach { used.insert($0.offset) }
                var control = hit.map(\.element.control).max() ?? .unknown
                for i in run.from...run.to {
                    let w = segments[i].way
                    if w.bits.contains(.signals) { control = .signals } else if w.bits.contains(.marked) { control = max(control, .marked) }
                }
                let road = hit.first { !$0.element.road.isEmpty }?.element.road ?? segments[run.from].way.name
                let side = r == 0 ? .straight : turn(heading(segments, upTo: run.from), heading(segments, from: run.from))
                steps.append(WalkStep(kind: .cross(control), instruction: crossText(road, control, side), at_m: at, length_m: 0, point: point))
                continue
            }
            if r == 0 { continue }
            if run.kind == .steps {
                steps.append(WalkStep(kind: .stairs, instruction: "Take the stairs", at_m: at, length_m: 0, point: point))
                continue
            }
            let side = turn(heading(segments, upTo: run.from), heading(segments, from: run.from))
            let afterCrossing = runs[r - 1].kind == .crossing || runs[r - 1].kind == .steps
            // A link a few metres long with no turn either side of it is not worth a sentence.
            if run.length < 12, r < runs.count - 1 { continue }
            if side == .straight, !afterCrossing, steps.last.map({ $0.instruction.hasSuffix(run.label) }) == true { continue }
            steps.append(WalkStep(kind: .turn(side), instruction: turnText(side, run.label), at_m: at, length_m: 0, point: point))
        }
        // Streets crossed without a drawn crosswalk.
        for (k, c) in crossings.enumerated() where !used.contains(k) {
            let at = segments[c.segment].at_m + segments[c.segment].length_m
            if steps.contains(where: { if case .cross = $0.kind { return abs($0.at_m - at) < 20 }; return false }) { continue }
            steps.append(WalkStep(kind: .cross(c.control), instruction: crossText(c.road, c.control, .straight), at_m: at, length_m: 0, point: segments[c.segment].b))
        }
        var side = ""
        if metres(end, asked) > 8, let last = segments.last {
            let d = (bearing(end, asked) - bearing(last.a, last.b) + 360).truncatingRemainder(dividingBy: 360)
            if d > 30 && d < 150 { side = ", on your right" } else if d > 210 && d < 330 { side = ", on your left" }
        }
        steps.append(WalkStep(kind: .arrive, instruction: "Arrive at your destination\(side)", at_m: total, length_m: 0, point: end))
        steps.sort { $0.at_m < $1.at_m }
        for i in 0..<(steps.count - 1) { steps[i].length_m = steps[i + 1].at_m - steps[i].at_m }
        return steps
    }

    private static func crossText(_ road: String, _ control: CrossingControl, _ side: TurnSide) -> String {
        let what = road.isEmpty ? "the street" : road
        let lead: String
        switch side {
        case .left, .slightLeft, .back: lead = "Turn left to cross \(what)"
        case .right, .slightRight: lead = "Turn right to cross \(what)"
        case .straight: lead = "Cross \(what)"
        }
        switch control {
        case .signals: return "\(lead) at the signal"
        case .marked: return "\(lead) at the crosswalk"
        case .unmarked, .unknown: return lead
        }
    }

    private static func turnText(_ side: TurnSide, _ label: String) -> String {
        switch side {
        case .straight: return "Continue onto \(label)"
        case .slightLeft: return "Bear left onto \(label)"
        case .slightRight: return "Bear right onto \(label)"
        case .left: return "Turn left onto \(label)"
        case .right: return "Turn right onto \(label)"
        case .back: return "Turn back onto \(label)"
        }
    }

    // MARK: notes

    private static func makeNotes(_ segments: [Segment], _ steps: [WalkStep], total: Double, startGap: Double, endGap: Double) -> [WalkNote] {
        var notes: [WalkNote] = []
        if startGap > 30 { notes.append(WalkNote(kind: .gap, from_m: 0, to_m: 0, text: "The mapped way starts \(distanceText(startGap)) from where you are. Find your own way to it.")) }

        // Stretches along a street with no sidewalk on the map.
        var open: (name: String, tag: SidewalkTag, kind: WayKind, from: Double, to: Double)?
        var quiet = 0.0
        func close() {
            defer { open = nil }
            guard let o = open, o.to - o.from >= 30 else { return }
            let name = o.name.isEmpty ? "an unnamed road" : o.name
            let far = distanceText(o.to - o.from)
            var text = o.tag == .no ? "The map shows no sidewalk on \(name) for \(far)." : "The map does not show a sidewalk on \(name) for \(far)."
            text += " Look for one. If there is none, keep to the left, facing traffic."
            if o.kind == .trunk || o.kind == .primary { text += " This is a busy road: check that you are willing to walk it before you set out." }
            notes.append(WalkNote(kind: o.tag == .no ? .noSidewalk : .unknownSidewalk, from_m: o.from, to_m: o.to, text: text))
        }
        for s in segments {
            let w = s.way, tag = w.bits.sidewalk
            let bare = w.kind.isStreet && w.kind != .livingStreet && w.kind != .service && tag != .yes
            let worth = bare && (w.kind.isMajor || tag == .no)
            if bare && !worth { quiet += s.length_m }
            guard worth else { close(); continue }
            if var o = open, o.name == w.name, (o.tag == .no) == (tag == .no) {
                o.to = s.at_m + s.length_m
                open = o
            } else {
                close()
                open = (w.name, tag, w.kind, s.at_m, s.at_m + s.length_m)
            }
        }
        close()
        if quiet >= 100 {
            notes.append(WalkNote(kind: .quietStreets, from_m: 0, to_m: total,
                                  text: "The map does not show sidewalks on \(distanceText(quiet)) of smaller streets on this walk. Look for them as you go."))
        }
        // Crossings with nothing on the map to stop the traffic.
        for st in steps {
            guard case let .cross(c) = st.kind, c < .marked else { continue }
            let what = c == .unmarked ? "The map shows an unmarked crossing here." : "The map shows no crosswalk or signal here."
            notes.append(WalkNote(kind: .crossing, from_m: st.at_m, to_m: st.at_m, text: "\(what) Look for one, and check traffic both ways before you step out."))
        }
        if let first = segments.first(where: { $0.way.kind == .steps }) {
            notes.append(WalkNote(kind: .stairs, from_m: first.at_m, to_m: first.at_m, text: "This walk has stairs. If you need a step-free way, check before you set out."))
        }
        let unlit = segments.filter { $0.way.bits.contains(.unlit) }.reduce(0) { $0 + $1.length_m }
        if unlit >= 50 {
            notes.append(WalkNote(kind: .unlit, from_m: 0, to_m: total, text: "The map marks \(distanceText(unlit)) of this walk as unlit. Check before you walk it after dark."))
        }
        if endGap > 30 { notes.append(WalkNote(kind: .gap, from_m: total, to_m: total, text: "The mapped way ends \(distanceText(endGap)) from your destination. Find your own way from there.")) }
        return notes
    }

    // MARK: angles

    /// The smaller angle between two bearings.
    static func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    /// Whether `x` lies on the clockwise arc from `a` to `b`.
    private static func between(_ x: Double, _ a: Double, _ b: Double) -> Bool {
        (x - a + 360).truncatingRemainder(dividingBy: 360) < (b - a + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The direction walked over the last 15 m before segment `i`.
    private static func heading(_ s: [Segment], upTo i: Int) -> Double {
        var j = i - 1, d = 0.0
        while j > 0 && d + s[j].length_m < 15 { d += s[j].length_m; j -= 1 }
        return bearing(s[max(0, j)].a, s[max(0, i - 1)].b)
    }

    /// The direction walked over the first 15 m from segment `i`.
    private static func heading(_ s: [Segment], from i: Int) -> Double {
        var j = i, d = 0.0
        while j < s.count - 1 && d + s[j].length_m < 15 { d += s[j].length_m; j += 1 }
        return bearing(s[i].a, s[j].b)
    }

    private static func turn(_ before: Double, _ after: Double) -> TurnSide {
        let d = (after - before + 540).truncatingRemainder(dividingBy: 360) - 180  // -180..<180, positive is right
        switch abs(d) {
        case ..<25: return .straight
        case ..<55: return d > 0 ? .slightRight : .slightLeft
        case ..<155: return d > 0 ? .right : .left
        default: return .back
        }
    }

    private static func compass(_ b: Double) -> String {
        ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"][Int((b + 22.5) / 45) % 8]
    }
}
