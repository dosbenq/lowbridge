import Foundation
import LowbridgeEngine

// What Beginner and New to US driving hear and see at each hard moment of a drive (docs/product/new-driver-cues.md). Pure
// functions of plain values. `MomentCoach` decides when; the app plays the sounds, speaks the lines and draws the cards.
// The rule every line keeps (tests check it): it names what to do with the car or where to look, and never says it is safe to go.

/// The four sounds. "Look" comes from the side to check: left, right or both.
public enum CoachSound: String, CaseIterable {
    case ready, slow, lookLeft, lookRight, lookBoth, onTrack
}

public enum CoachSide: String { case left, right, both
    public var sound: CoachSound { switch self { case .left: .lookLeft; case .right: .lookRight; case .both: .lookBoth } }
}

/// One thing to check: the words that name it, the few words on the card, and the side it is on. `short`: its words once the driver has
/// heard the long form a few times on this drive (`MomentCoach.learned`); nil: always said whole.
public struct CoachCheck: Equatable {
    public var words: String, label: String, side: CoachSide, short: String?
    public init(_ words: String, _ label: String, _ side: CoachSide, short: String? = nil) { self.words = words; self.label = label; self.side = side; self.short = short }
    var brief: CoachCheck { CoachCheck(short ?? words, label, side) }
}

/// The drawings of the cards (Artwork/coach/pictures.mjs draws them). Those with checks have one version per check, with that check lit.
public enum CoachPicture: String, CaseIterable {
    case rightTurn, leftTurn, endOfRoad, stopSign, allWay, stopLook, circle, shoulderRight, shoulderLeft, tracks, children, giveWay, uTurn, noTurnOnRed
    /// The picture with check `i` lit.
    public func image(_ i: Int) -> String { "coach-\(rawValue)-\(min(max(i, 0), steps - 1))" }
    public var steps: Int { switch self { case .stopLook: 3; case .children, .noTurnOnRed: 1; default: 2 } }
}

/// The picture card under the turn card.
public enum CoachCard: Equatable {
    /// What to do with the car: a blinking signal arrow, a road sign or a plain symbol, with two short lines.
    public enum Glyph: Equatable { case signalLeft, signalRight, sign(RoadWarning.Kind), circle, uTurn, ahead }
    case act(Glyph, title: String, note: String)
    /// Where to look, in order. The app lights each check as its words are said.
    case checks([CoachCheck], CoachPicture)
    /// One thing to look for while the car stands still.
    case notice(CoachPicture, title: String, note: String)
}

/// A place on the route that is hard for a new driver.
public struct DriveMoment: Equatable {
    public enum Kind: Equatable { case turn, uTurn, roundabout, exit, ramp, merge, split, stop, yield, light, rail, school, bump }
    public enum Control: Equatable { case none, light, stop, allWay, yield }
    public var kind: Kind
    public var side = CoachSide.both     // the way the car turns; `both`: straight on. For a merge, the side the main road is on
    public var control = Control.none
    public var at_m: Double              // along the route, from its start
    public var step: Int?                // the maneuver it is; nil: a place on the way
    public var slight = false            // "Bear right", not "Turn right"
    public var endOfRoad = false         // a T: nobody comes from ahead
    public var roundaboutExit: Int?
    public var exitNumber = ""           // as on the sign: "33A-B"
    public var onto = ""                 // as spoken, after "onto": the street turned into, "the ramp"
    public var sign = ""                 // as spoken, what the sign at an exit, ramp or split says: "for I 40 east", "toward Raleigh"
    public var lightBefore = false       // another light comes shortly before this one: "at the light" could be taken for it
    public var inNYC = false
    public var place: String             // where on the ground, to know the same place on another route
    public init(kind: Kind, at_m: Double, step: Int? = nil, place: String = "") { self.kind = kind; self.at_m = at_m; self.step = step; self.place = place }

    /// Exits, merges and splits are met at speed and need the mirror first: they are told earlier.
    public var early: Bool { [.exit, .merge, .split].contains(kind) }
    /// The car should slow down before it. Not on a highway: an exit is slowed for on its ramp, and a merge needs speed.
    public var slows: Bool { !early && kind != .ramp && kind != .light }

    /// Every hard moment of the route, in order. A light, sign or crossing within `sameJunction_m` of a maneuver belongs to it.
    public static let sameJunction_m = 40.0
    public static func all(maneuvers ms: [Maneuver], warnings: [RoadWarning]) -> [DriveMoment] {
        var out: [DriveMoment] = [], at = 0.0, taken = Set<String>()
        for (i, m) in ms.enumerated() {
            if i > 0 { at += ms[i - 1].distance_m }
            guard i > 0, let kind = kind(m) else { continue }
            let here = warnings.filter { abs($0.at_m - at) < sameJunction_m && [.stop, .giveWay, .signals].contains($0.kind) }
            here.forEach { taken.insert($0.id) }
            var d = DriveMoment(kind: kind, at_m: at, step: i, place: place(m.type, m.location.lat, m.location.lon))
            let mod = m.modifier ?? ""
            d.side = mod.contains("left") ? .left : mod.contains("right") ? .right : .both
            if kind == .merge { d.side = mergeSide(before: m.bearing_before_deg, after: m.bearing_after_deg) }
            d.slight = mod.hasPrefix("slight")
            d.control = here.contains { $0.kind == .signals } ? .light : here.first { $0.kind == .stop }.map { $0.detail == "all" ? .allWay : .stop }
                ?? (here.contains { $0.kind == .giveWay } ? .yield : .none)
            d.endOfRoad = m.instruction.hasPrefix("At the end of the road")
            d.roundaboutExit = m.roundabout_exit; d.exitNumber = m.exit_ref
            d.onto = named(m, [" onto "])
            d.sign = named(m, [" onto ", " to stay on ", " for ", " toward "], withWord: true)
            d.lightBefore = d.control == .light && warnings.contains { $0.kind == .signals && at - $0.at_m >= sameJunction_m && at - $0.at_m < 260 }
            d.inNYC = Coaching.inNewYorkCity(latitude: m.location.lat, longitude: m.location.lon)
            out.append(d)
        }
        for w in warnings where !taken.contains(w.id) {
            let kind: Kind? = switch w.kind { case .stop: .stop; case .giveWay: .yield; case .signals: .light; case .railCrossing: .rail; case .schoolZone: .school; case .calming: .bump; default: nil }
            guard let kind else { continue }
            var d = DriveMoment(kind: kind, at_m: w.at_m, place: w.placeKey)
            if kind == .stop { d.control = w.detail == "all" ? .allWay : .stop }
            out.append(d)
        }
        return out.sorted { $0.at_m < $1.at_m }
    }

    /// The first name after one of `words` in the engine's instruction, as it is spoken. Empty when there is none, or it is too long to take in.
    private static func named(_ m: Maneuver, _ words: [String], withWord: Bool = false) -> String {
        let line = VoicePrompt.oneRamp(m.instruction)
        guard let at = words.compactMap({ w in line.range(of: w) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return "" }
        var name = String(line[at.upperBound...])
        for cut in [" onto ", " for ", " toward ", " / "] { if let c = name.range(of: cut) { name = String(name[..<c.lowerBound]) } }
        guard !name.isEmpty, name.split(separator: " ").count <= longestName else { return "" }
        return VoicePrompt.speakable(withWord ? line[at].dropFirst() + name : name)
    }
    static let longestName = 6

    private static func place(_ type: String, _ lat: Double, _ lon: Double) -> String { "\(type)@\(Int((lat * 1e4).rounded())),\(Int((lon * 1e4).rounded()))" }

    /// Which side the main road is on for a car at the end of a ramp. A ramp that joins from the right (almost all) runs towards the road and
    /// then turns right to follow it; one that joins from the left turns left. So a "slight_right" merge has the road on its LEFT.
    /// Counted on the 78,705 US highway merges whose side the map shows (Dec 2026): this is wrong at 0.8% of them, always saying left at 4.8%.
    static func mergeSide(before: Double, after: Double) -> CoachSide {
        let turn = (after - before + 540).truncatingRemainder(dividingBy: 360) - 180
        return turn <= -3 ? .right : .left
    }

    /// The engine's maneuver names. A name change ("continue"), a start and an arrival are not hard moments.
    static func kind(_ m: Maneuver) -> Kind? {
        switch m.type {
        case "turn": (m.modifier ?? "").contains("left") || (m.modifier ?? "").contains("right") ? .turn : nil
        case "u_turn": .uTurn
        case "roundabout": .roundabout
        case "off_ramp": .exit
        case "on_ramp": m.instruction.hasPrefix("Turn ") ? .turn : .ramp
        case "merge": .merge
        case "fork", "keep": .split
        default: nil
        }
    }
}

/// The words, sounds and cards for one moment. A line is said the way a driving instructor says it: the place first ("At the light"),
/// then what to do there, because a new driver who hears "turn right" first may turn at the first opening.
public struct CoachScript: Equatable {
    /// `line`: the shortest form, which has no name in it. What is said is `lines(for:...)`.
    public struct Ready: Equatable { public var sound: CoachSound, line: String?, card: CoachCard }
    public struct Standing: Equatable { public var line: String, card: CoachCard, checks: [CoachCheck] = [] }
    /// What to do with the car. A nil line is a sound and a card only.
    public var ready: Ready?
    /// The way to go in two or three words, for a turn so close after another that `ready` found no room.
    public var order: String?
    /// Where to look, in order. Empty: nothing to say.
    public var look: [CoachCheck] = []
    public var picture = CoachPicture.rightTurn
    /// Said once if the car is standing there.
    public var standing: Standing?

    static let lookBothWays = [CoachCheck("Stop fully,", "Stop fully", .both), CoachCheck("then look left, right, and left again.", "Left, right, left", .left, short: "then left, right, left.")]
    static let stopLook = [CoachCheck("Look left,", "Left", .left, short: "Left,"), CoachCheck("then right,", "Right", .right, short: "right,"), CoachCheck("then left again.", "Left again", .left, short: "left again.")]
    static func shoulder(_ s: CoachSide) -> [CoachCheck] {
        let way = s == .left ? "left" : "right"
        return [CoachCheck("Check your mirror,", "Mirror", s, short: "Mirror,"), CoachCheck("then look over your \(way) shoulder.", "Over your shoulder", s, short: "then \(way) shoulder.")]
    }

    /// The first light the car drives straight through on a trip; the later ones are the sound alone.
    public static let firstLight = "Traffic light ahead. Be ready to stop."
    /// Instead of "Rerouting": nobody should swerve or brake to save a turn.
    public static let missed = "That's okay. Keep going. I'm finding a new way."
    public static let missedCard = CoachCard.act(.ahead, title: "That's okay", note: "Keep going")

    /// Once the car is on the ramp of an exit, still at highway speed. The map does not have the ramp's own speed, so the driver is told where it stands.
    public static let rampSpeed = "Look for the ramp's speed sign, and slow down to it."
    /// Behind "You have arrived".
    public static let pullOver = "Signal before you pull over."

    /// "Get ready to move one lane right. Signal first.": the lane estimate is sure of the lane (`LaneMove`). The mirror and the shoulder come
    /// next, so the line does not say "move" as something to do now.
    public static func laneMove(_ n: Int) -> String {
        let word = ["one", "two", "three", "four"]
        return "Get ready to move \(abs(n) <= word.count ? word[abs(n) - 1] : "\(abs(n))") \(abs(n) == 1 ? "lane" : "lanes") \(n > 0 ? "right" : "left"). Signal first."
    }

    static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth"]
    private static func exit(_ m: DriveMoment) -> String? { m.roundaboutExit.flatMap { $0 > 0 && $0 <= ordinals.count ? "\(ordinals[$0 - 1]) exit" : nil } }
    /// Nearer than this a distance is over before it is said.
    static let justAhead_m = 45.0

    /// "At the light", "At the end of the road", "In 300 feet". Nil distance: only what the driver can see there, or nothing.
    private static func place(_ m: DriveMoment, d: Double?, metric: Bool) -> String? {
        switch m.control {
        case .light where !m.lightBefore: return "At the light"
        case .stop, .allWay: return "At the stop sign"
        case .yield: return "At the yield sign"
        default: break
        }
        if m.endOfRoad { return "At the end of the road" }
        guard let d else { return nil }
        return d < justAhead_m ? "Just ahead" : "In \(metric ? MetricSpeech.distance(d) : VoicePrompt.distance(d))"
    }

    /// What "get ready" can say, best first; the first that fits before "look" is said. `d`: metres to the place, nil where it is not known.
    /// `name`: the street or the sign has not just been said. `then`: the turn that follows at once (`thenWithin`), in words. `brief`: the
    /// driver has been told to slow down for a few turns by now, and the card and the amber line still say it.
    public static func lines(for m: DriveMoment, d: Double? = nil, name: Bool = false, then: String? = nil, brief: Bool = false, metric: Bool = false) -> [String] {
        let way = m.side == .left ? "left" : "right", spot = place(m, d: d, metric: metric)
        func at(_ s: String) -> String { spot.map { "\($0), \(s)" } ?? s.prefix(1).uppercased() + s.dropFirst() }
        let next = then.map { ", then \($0)" } ?? "", sign = m.sign.isEmpty ? "" : " " + m.sign
        /// The whole line, the one without the name, and the shortest.
        func forms(_ body: (_ name: String, _ next: String) -> String, _ named: String) -> [String] {
            var out = [body(then == nil ? named : "", next), body("", next), body("", "")]
            for i in out.indices.reversed().dropLast() where out[i] == out[i - 1] { out.remove(at: i) }
            return out
        }
        switch m.kind {
        case .turn:
            let ramp = m.onto.hasSuffix("ramp"), onto = m.onto.isEmpty ? "" : " onto \(m.onto)"  // a ramp is always said: it leads to a highway
            let turn = "\(m.slight ? "bear" : "turn") \(way)", end = brief ? "Signal." : "Signal, and slow down."
            // "At the light" is not said where another light comes first: the street's name then tells the two apart
            let all = forms({ at("\(turn)\($0)\($1). \(end)") }, name || ramp || m.lightBefore ? onto : "")
            return spot == nil ? all : all + [turn.prefix(1).uppercased() + turn.dropFirst() + ". \(end)"]
        case .uTurn: return (spot == nil ? [] : [at("make a U-turn. Signal left, and slow down.")]) + ["Make a U-turn. Signal left, and slow down."]
        case .roundabout:
            guard let e = exit(m) else { return ["Roundabout ahead. Slow down."] }
            return forms({ "At the roundabout, take the \(e)\($0)\($1). Slow down." }, name && !m.onto.isEmpty ? " onto \(m.onto)" : "")
        case .exit:
            let after = then.map { " Then \($0)." } ?? ""
            if !m.exitNumber.isEmpty { return forms({ _, n in VoicePrompt.speakable("Exit \(m.exitNumber) is next. Signal \(way).") + (n.isEmpty ? "" : after) }, "") }
            return forms({ "Your exit is next\($0.isEmpty ? "" : ",\($0)"). Signal \(way).\($1.isEmpty ? "" : after)" }, sign)
        case .ramp:
            let where_ = m.side == .both ? " ahead" : " on the \(way)"  // most ramps: the way straight on leads up them
            return forms({ n, t in m.control == .none ? "Take the ramp\(where_)\(n)\(t)." : at("take the ramp\(where_)\(n)\(t).") }, name ? sign : "")
        case .merge: return ["You'll merge soon. Signal \(m.side == .right ? "right" : "left"), and match the speed of traffic."]
        case .split: return forms({ "The road splits ahead. Keep \(way)\($0)\($1)." }, name ? sign : "")
        case .stop: return [m.control == .allWay ? "All-way stop ahead. Slow down." : "Stop sign ahead. Slow down."]
        case .yield: return ["Yield sign ahead. Slow down."]
        case .rail: return ["Railroad tracks ahead. Slow down."]
        case .school: return ["School zone. Slow down."]
        case .bump, .light: return []
        }
    }

    /// How far on the next turn still counts as "then": what the car covers in about ten seconds after a turn, and after an exit.
    static func thenWithin(_ m: DriveMoment) -> Double { m.early ? 250 : 100 }
    /// The turn `n` after `m`, as said behind "then": "turn left", "turn left again", "keep right again". Nil when it needs a line of its own.
    static func then(_ n: DriveMoment, after m: DriveMoment) -> String? {
        guard [.turn, .uTurn, .split, .exit].contains(n.kind), let order = CoachScript(n).order else { return nil }
        return VoicePrompt.lowered(String(order.dropLast())) + (m.kind == n.kind && [.turn, .split].contains(m.kind) && m.side == n.side && m.slight == n.slight ? " again" : "")
    }

    public init(_ m: DriveMoment) {
        let left = m.side == .left, way = left ? "left" : "right", line = Self.lines(for: m).last
        let signal = CoachCard.act(left ? .signalLeft : .signalRight, title: "Signal \(way)", note: "Slow down")
        switch m.kind {
        case .turn:
            order = "\(m.slight ? "Bear" : "Turn") \(way)."
            ready = Ready(sound: .ready, line: line, card: signal)
            if m.control == .stop || m.control == .allWay { sign(m); return }
            if left && m.endOfRoad {
                look = [CoachCheck("Look both ways for cars,", "Cars both ways", .both, short: "Cars both ways,"), CoachCheck("then for people crossing.", "People", .left, short: "then people.")]; picture = .endOfRoad
            } else if left {
                look = [CoachCheck("Watch for oncoming cars,", "Oncoming cars", .both, short: "Oncoming cars,"), CoachCheck("then people crossing.", "People", .left, short: "then people.")]; picture = .leftTurn
                if m.control == .light {
                    standing = Standing(line: "On a green light with no arrow, oncoming cars go first.", card: .notice(.leftTurn, title: "Plain green?", note: "Oncoming cars still go first."))
                }
            } else {
                look = [CoachCheck("Watch for people crossing,", "People", .right, short: "People,"), CoachCheck("then cars from the left.", "Cars from the left", .left)]; picture = .rightTurn
                if m.control == .light {
                    standing = m.inNYC
                        ? Standing(line: "New York City has no right on red. Wait for green.", card: .notice(.noTurnOnRed, title: "Red light?", note: "No right on red in New York City."))
                        : Standing(line: "If it's red, look for a No Turn on Red sign. Not sure? Wait for green.",
                                   card: .notice(.noTurnOnRed, title: "Red light?", note: "Look for this sign. Not sure? Wait for green."))
                }
            }
        case .uTurn:
            order = "Make a U-turn."
            ready = Ready(sound: .ready, line: line, card: .act(.uTurn, title: "U-turn", note: "Signal left, slow down"))
            look = [CoachCheck("Look for a No U-Turn sign,", "No U-Turn sign?", .both), CoachCheck("then for oncoming cars.", "Oncoming cars", .both)]; picture = .uTurn
        case .roundabout:
            let exit = Self.exit(m)
            order = exit.map { "Take the \($0)." }
            ready = Ready(sound: .ready, line: line, card: .act(.circle, title: "Roundabout", note: exit.map { "Slow down, \($0)" } ?? "Slow down"))
            look = [CoachCheck("Look left.", "Look left", .left), CoachCheck("Cars in the circle go first.", "Yield to the circle", .both)]; picture = .circle
        case .exit:
            order = "Take the exit."
            ready = Ready(sound: .ready, line: line, card: .act(left ? .signalLeft : .signalRight, title: "Signal \(way)", note: m.exitNumber.isEmpty ? "Your exit is next" : "Exit \(m.exitNumber) is next"))
            look = Self.shoulder(left ? .left : .right); picture = left ? .shoulderLeft : .shoulderRight
        case .ramp:
            ready = Ready(sound: .ready, line: line, card: m.side == .both ? .act(.ahead, title: "Take the ramp", note: "Straight ahead")
                          : .act(left ? .signalLeft : .signalRight, title: "Signal \(way)", note: "Take the ramp"))
        case .merge:  // the gap to find is on the left almost everywhere in the US; where it is not, the words and the sound come from the right
            let right = m.side == .right
            order = "Merge ahead."
            ready = Ready(sound: .ready, line: line, card: .act(right ? .signalRight : .signalLeft, title: right ? "Signal right" : "Signal left", note: "Match their speed"))
            look = Self.shoulder(right ? .right : .left); picture = right ? .shoulderRight : .shoulderLeft
        case .split:
            order = "Keep \(way)."
            ready = Ready(sound: .ready, line: line, card: .act(left ? .signalLeft : .signalRight, title: "Keep \(way)", note: "The road splits"))
            look = Self.shoulder(left ? .left : .right); picture = left ? .shoulderLeft : .shoulderRight
        case .stop:
            ready = Ready(sound: .slow, line: line, card: .act(.sign(.stop), title: m.control == .allWay ? "All-way stop" : "Stop sign", note: "Slow down"))
            sign(m)
        case .yield:
            ready = Ready(sound: .slow, line: line, card: .act(.sign(.giveWay), title: "Yield", note: "Slow down"))
            look = [CoachCheck("Be ready to stop,", "Be ready to stop", .both), CoachCheck("and look left for cars.", "Look left", .left)]; picture = .giveWay
        case .rail:
            ready = Ready(sound: .slow, line: line, card: .act(.sign(.railCrossing), title: "Railroad tracks", note: "Slow down"))
            look = [CoachCheck("Look both ways,", "Look both ways", .both), CoachCheck("and never stop on the tracks.", "Never stop on the tracks", .both)]; picture = .tracks
        case .school:
            ready = Ready(sound: .slow, line: line, card: .act(.sign(.schoolZone), title: "School zone", note: "Slow down"))
            look = [CoachCheck("Watch for children near the road.", "Children near the road", .both)]; picture = .children
        case .bump:
            ready = Ready(sound: .slow, line: nil, card: .act(.sign(.calming), title: "Speed bump", note: "Slow down"))
        case .light: break  // `MomentCoach` handles these: a sound, and once a trip a line
        }
    }

    /// At a stop sign the order is the same whichever way the car goes on: stop, then look.
    private mutating func sign(_ m: DriveMoment) {
        picture = .stopSign
        guard m.control == .allWay else { look = Self.lookBothWays; return }
        picture = .allWay
        look = [CoachCheck("Stop fully.", "Stop fully", .both), CoachCheck("Whoever stopped first goes first.", "First to stop goes first", .both, short: "First to stop goes first.")]
        standing = Standing(line: Self.stopLook.map(\.words).joined(separator: " "), card: .checks(Self.stopLook, .stopLook), checks: Self.stopLook)
    }
}
