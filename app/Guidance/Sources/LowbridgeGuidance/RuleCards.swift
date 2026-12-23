import Foundation

/// ND-3: the rule cards of docs/product/new-driver-cues.md, word for word. A card says what to look for and check and leaves
/// the decision to the driver; none says it is safe or clear to go. State wording exists only for the states the script lists:
/// New York City differs for right on red; North Carolina and California match the default wording, so they have no variant.
public struct RuleCard: Equatable, Identifiable {
    public enum Topic: String, CaseIterable { case rightOnRed, leftOnRed, leftAcross, stop, yield, signal, roundabout, merge, exit, laneChange, schoolZone, schoolBus, railCrossing }
    public var topic: Topic
    public var title: String
    public var text: String
    public var id: String { topic.rawValue }
}

public enum RuleCards {
    public static func card(_ t: RuleCard.Topic, inNYC: Bool = false) -> RuleCard {
        if t == .rightOnRed, inNYC {
            return RuleCard(topic: t, title: "Right on red in New York City",
                            text: "In New York City, right on red is not allowed unless a sign says it is. Wait for green.")
        }
        let (title, text): (String, String) = switch t {
        case .rightOnRed: ("Right turn at a light", "If the light is red, come to a full stop at the line. Look for a NO TURN ON RED sign. If there is none, turn right only after you have checked for people crossing and for cars coming from your left, and only when you can go without cutting anyone off. If you are not sure, wait for green.")
        case .leftOnRed: ("Left on red", "Some states allow a left turn on red, usually only from a one-way street onto a one-way street, after a full stop, if no sign forbids it. Not in New York City. If you are not sure, wait for green.")
        case .leftAcross: ("Left turn across traffic", "On a plain green light, oncoming cars go first. Pull forward, keep wheels straight, and turn only when there is a gap. With a green arrow, still check the crosswalk. Never turn left just because the car behind you is waiting.")
        case .stop: ("Stop signs", "Stop completely at the line, even if nothing is coming. At an all-way stop, the first car to arrive goes first. If two arrive together, the driver on the left gives way to the driver on the right. A driver turning left gives way to a car coming straight. If it's unclear, let the other driver go first.")
        case .yield: ("Yield signs", "Slow down and be ready to stop. Go only when you will not make another driver brake.")
        case .signal: ("Traffic lights", "A yellow light means stop if you can do so safely. A red light means stop at the line. Never stop in the middle of the intersection.")
        case .roundabout: ("Roundabouts", "Slow down, give way to traffic already in the circle, then enter to the right and go counter-clockwise. Don't stop inside it. Signal right when you leave. In a two-lane roundabout, pick your lane before you enter.")
        case .merge: ("Merging onto a highway", "Use the ramp to speed up to the speed of the highway. Signal, find a gap, and merge. Cars already on the highway have the right of way. Don't stop on the ramp unless you must.")
        case .exit: ("Highway exits", "Signal early, move into the exit lane, then slow down on the ramp, not on the highway. If you miss the exit, keep going; the app will find another route.")
        case .laneChange: ("Changing lanes", "Signal, check your mirror and over your shoulder, then move over one lane at a time.")
        case .schoolZone: ("School zones", "Slow down when the school-zone sign says so. Stop for people in the crosswalk. The app only knows school zones where the map has them, so also look for the sign.")
        case .schoolBus: ("School buses", "When a school bus shows red flashing lights and a stop arm, stop. On a road without a divider, stop in both directions. On a divided road, rules differ by state; if you are not sure, stop. Stay stopped until the lights go off and the bus moves.")
        case .railCrossing: ("Railroad crossings", "Never stop on the tracks. If the gates are down, wait.")
        }
        return RuleCard(topic: t, title: title, text: text)
    }

    public static var all: [RuleCard] { RuleCard.Topic.allCases.map { card($0) } }

    // MARK: seen once

    static let seenKey = "ruleCardsSeen"
    public static func seen(_ d: UserDefaults = .standard) -> Set<RuleCard.Topic> {
        Set((d.stringArray(forKey: seenKey) ?? []).compactMap(RuleCard.Topic.init(rawValue:)))
    }
    public static func markSeen(_ t: RuleCard.Topic, _ d: UserDefaults = .standard) {
        d.set((seen(d).union([t])).map(\.rawValue).sorted(), forKey: seenKey)
    }
}

/// ND-4: "On this route: 2 left turns across traffic, 1 roundabout, 1 highway merge." Before a Beginner's drive, and again after it.
public enum CoachSummary {
    public struct Step: Equatable {
        public var type: String, modifier: String?, at_m: Double, inNYC: Bool
        public init(type: String, modifier: String?, at_m: Double, inNYC: Bool) { self.type = type; self.modifier = modifier; self.at_m = at_m; self.inNYC = inNYC }
    }
    public struct Item: Equatable, Identifiable {
        public var topic: RuleCard.Topic, count: Int, phrase: String, inNYC: Bool
        public var id: String { topic.rawValue }
    }

    /// The situations on the route, in the script's order, with how many of each. Only what the map shows: a signal at a right turn,
    /// the roundabouts, merges, exits, left turns and the warnings.
    public static func items(steps: [Step], warnings: [RoadWarning]) -> [Item] {
        var n: [RuleCard.Topic: Int] = [:], nyc = false
        for s in steps {
            let signal = warnings.contains { $0.kind == .signals && abs($0.at_m - s.at_m) < NewDriverCoach.sameJunction_m }
            guard let topic = topic(s, signal: signal) else { continue }
            n[topic, default: 0] += 1
            if topic == .rightOnRed && s.inNYC { nyc = true }
        }
        for w in warnings {
            switch w.kind {
            case .schoolZone: n[.schoolZone, default: 0] += 1
            case .railCrossing: n[.railCrossing, default: 0] += 1
            default: break
            }
        }
        return RuleCard.Topic.allCases.compactMap { t in
            guard let c = n[t], c > 0 else { return nil }
            return Item(topic: t, count: c, phrase: phrase(t, c), inNYC: t == .rightOnRed && nyc)
        }
    }

    static func topic(_ s: Step, signal: Bool) -> RuleCard.Topic? {
        switch s.type {
        case "roundabout", "rotary": return .roundabout
        case "merge": return .merge
        case "off ramp": return .exit
        case "turn", "end of road":
            let m = s.modifier ?? ""
            if m == "left" || m == "sharp left" { return .leftAcross }
            if (m == "right" || m == "sharp right") && signal { return .rightOnRed }
            return nil
        default: return nil
        }
    }

    static func phrase(_ t: RuleCard.Topic, _ c: Int) -> String {
        let one = c == 1
        switch t {
        case .leftAcross: return "\(c) left turn\(one ? "" : "s") across traffic"
        case .rightOnRed: return "\(c) right turn\(one ? "" : "s") at a light"
        case .roundabout: return "\(c) roundabout\(one ? "" : "s")"
        case .merge: return "\(c) highway merge\(one ? "" : "s")"
        case .exit: return "\(c) highway exit\(one ? "" : "s")"
        case .schoolZone: return "\(c) school zone\(one ? "" : "s")"
        case .railCrossing: return "\(c) railroad crossing\(one ? "" : "s")"
        default: return "\(c)"
        }
    }

    /// "On this route: 2 left turns across traffic, 1 roundabout." nil when nothing on the route needs a mention.
    public static func sentence(_ items: [Item], lead: String = "On this route") -> String? {
        items.isEmpty ? nil : lead + ": " + items.map(\.phrase).joined(separator: ", ") + "."
    }

    /// Before a drive on a weekday (Monday to Friday; `weekday` is `Calendar` numbering, 1 = Sunday).
    public static func schoolBusReminder(weekday: Int) -> String? {
        (2...6).contains(weekday) ? "School buses may be on your route." : nil
    }
}
