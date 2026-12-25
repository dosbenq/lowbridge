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

/// One thing to check: the words that name it, the few words on the card, and the side it is on.
public struct CoachCheck: Equatable {
    public var words: String, label: String, side: CoachSide
    public init(_ words: String, _ label: String, _ side: CoachSide) { self.words = words; self.label = label; self.side = side }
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

/// The words, sounds and cards for one moment.
public struct CoachScript: Equatable {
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

    static let lookBothWays = [CoachCheck("Stop fully.", "Stop fully", .both), CoachCheck("Look left, right, and left again.", "Left, right, left", .left)]
    static let stopLook = [CoachCheck("Look left.", "Left", .left), CoachCheck("Right.", "Right", .right), CoachCheck("And left again.", "Left again", .left)]
    static func shoulder(_ s: CoachSide) -> [CoachCheck] { [CoachCheck("Mirror.", "Mirror", s), CoachCheck("Then over your shoulder.", "Over your shoulder", s)] }

    /// The first light the car drives straight through on a trip; the later ones are the sound alone.
    public static let firstLight = "Light ahead. Be ready to stop."
    /// Instead of "Rerouting": nobody should swerve or brake to save a turn.
    public static let missed = "That's okay. Keep going. I'm finding a new way."
    public static let missedCard = CoachCard.act(.ahead, title: "That's okay", note: "Keep going")

    /// "Move one lane right.": the lane estimate is sure of the lane (`LaneMove`).
    public static func laneMove(_ n: Int) -> String {
        let word = ["one", "two", "three", "four"]
        return "Move \(abs(n) <= word.count ? word[abs(n) - 1] : "\(abs(n))") \(abs(n) == 1 ? "lane" : "lanes") \(n > 0 ? "right" : "left")."
    }

    public init(_ m: DriveMoment) {
        let left = m.side == .left, way = left ? "left" : "right"
        let at = switch m.control { case .light: " at the light"; case .stop, .allWay: " at the stop sign"; case .yield: " at the yield sign"; case .none: "" }
        let signal = CoachCard.act(left ? .signalLeft : .signalRight, title: "Signal \(way)", note: "Slow down")
        switch m.kind {
        case .turn:
            order = "\(m.slight ? "Bear" : "Turn") \(way)."
            ready = Ready(sound: .ready, line: "\(m.slight ? "Bear" : "Turn") \(way)\(at). Signal, and slow down.", card: signal)
            if m.control == .stop || m.control == .allWay { sign(m); return }
            if left && m.endOfRoad {
                look = [CoachCheck("Cars both ways.", "Cars both ways", .both), CoachCheck("Then people.", "People", .left)]; picture = .endOfRoad
            } else if left {
                look = [CoachCheck("Oncoming cars first.", "Oncoming cars", .both), CoachCheck("Then people.", "People", .left)]; picture = .leftTurn
                if m.control == .light {
                    standing = Standing(line: "On a plain green light, oncoming cars still go first.", card: .notice(.leftTurn, title: "Plain green?", note: "Oncoming cars still go first."))
                }
            } else {
                look = [CoachCheck("People first.", "People", .right), CoachCheck("Then cars from the left.", "Cars from the left", .left)]; picture = .rightTurn
                if m.control == .light {
                    standing = m.inNYC
                        ? Standing(line: "New York City has no right on red. Wait for green.", card: .notice(.noTurnOnRed, title: "Red light?", note: "No right on red in New York City."))
                        : Standing(line: "If it's red, look for a No Turn on Red sign. Not sure? Wait for green.",
                                   card: .notice(.noTurnOnRed, title: "Red light?", note: "Look for this sign. Not sure? Wait for green."))
                }
            }
        case .uTurn:
            order = "Make a U-turn."
            ready = Ready(sound: .ready, line: "Make a U-turn\(m.control == .light ? at : ""). Signal, and slow down.", card: .act(.uTurn, title: "U-turn", note: "Signal left, slow down"))
            look = [CoachCheck("Look for a No U-Turn sign.", "No U-Turn sign?", .both), CoachCheck("Then oncoming cars.", "Oncoming cars", .both)]; picture = .uTurn
        case .roundabout:
            let ord = ["first", "second", "third", "fourth", "fifth", "sixth"]
            let exit = m.roundaboutExit.flatMap { $0 > 0 && $0 <= ord.count ? "\(ord[$0 - 1]) exit" : nil }
            order = exit.map { "Take the \($0)." }
            ready = Ready(sound: .ready, line: "Roundabout. Slow down." + (exit.map { " Take the \($0)." } ?? ""),
                          card: .act(.circle, title: "Roundabout", note: exit.map { "Slow down, \($0)" } ?? "Slow down"))
            look = [CoachCheck("Look left.", "Look left", .left), CoachCheck("Yield to the circle.", "Yield to the circle", .both)]; picture = .circle
        case .exit:
            order = "Take the exit."
            let which = m.exitNumber.isEmpty ? "Your exit is next" : "Exit \(m.exitNumber) is next"
            ready = Ready(sound: .ready, line: VoicePrompt.speakable("\(which). Signal \(way)."), card: .act(left ? .signalLeft : .signalRight, title: "Signal \(way)", note: which))
            look = Self.shoulder(left ? .left : .right); picture = left ? .shoulderLeft : .shoulderRight
        case .ramp:
            ready = Ready(sound: .ready, line: "Take the ramp\(at).", card: .act(left ? .signalLeft : .signalRight, title: "Signal \(way)", note: "Take the ramp"))
        case .merge:  // the gap to find is on the left almost everywhere in the US; where it is not, the words say so
            let right = m.side == .right
            order = "Merge ahead."
            ready = Ready(sound: .ready, line: "Merging soon. Signal\(right ? " right" : ""), and match their speed.",
                          card: .act(right ? .signalRight : .signalLeft, title: right ? "Signal right" : "Signal left", note: "Match their speed"))
            look = Self.shoulder(right ? .right : .left); picture = right ? .shoulderRight : .shoulderLeft
        case .split:
            order = "Keep \(way)."
            ready = Ready(sound: .ready, line: "Keep \(way) at the split.", card: .act(left ? .signalLeft : .signalRight, title: "Keep \(way)", note: "The road splits"))
            look = Self.shoulder(left ? .left : .right); picture = left ? .shoulderLeft : .shoulderRight
        case .stop:
            let all = m.control == .allWay
            ready = Ready(sound: .slow, line: all ? "All-way stop ahead. Slow down." : "Stop sign ahead. Slow down.",
                          card: .act(.sign(.stop), title: all ? "All-way stop" : "Stop sign", note: "Slow down"))
            sign(m)
        case .yield:
            ready = Ready(sound: .slow, line: "Yield ahead. Slow down.", card: .act(.sign(.giveWay), title: "Yield", note: "Slow down"))
            look = [CoachCheck("Be ready to stop.", "Be ready to stop", .both), CoachCheck("Look left.", "Look left", .left)]; picture = .giveWay
        case .rail:
            ready = Ready(sound: .slow, line: "Railroad tracks ahead. Slow down.", card: .act(.sign(.railCrossing), title: "Railroad tracks", note: "Slow down"))
            look = [CoachCheck("Look both ways.", "Look both ways", .both), CoachCheck("Never stop on the tracks.", "Never stop on the tracks", .both)]; picture = .tracks
        case .school:
            ready = Ready(sound: .slow, line: "School zone. Slow down.", card: .act(.sign(.schoolZone), title: "School zone", note: "Slow down"))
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
        look = [CoachCheck("Stop fully.", "Stop fully", .both), CoachCheck("First to stop goes first.", "First to stop goes first", .both)]
        standing = Standing(line: Self.stopLook.map(\.words).joined(separator: " "), card: .checks(Self.stopLook, .stopLook), checks: Self.stopLook)
    }
}
