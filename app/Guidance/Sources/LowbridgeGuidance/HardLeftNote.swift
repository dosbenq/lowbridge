import LowbridgeEngine

/// What the route screen says about "Avoid hard lefts" for the selected route. The map does not show every light, so it never says there is
/// none: it says what the map shows and what to look for.
public struct HardLeftNote: Equatable {
    public var title: String
    /// The hard lefts that stay on the route, in driving order ("Left onto Ellis Road").
    public var turns: [String] = []
    public var text: String
    /// True when the route has none on the map.
    public var clear: Bool

    /// The most turns listed by name.
    static let listed = 3

    /// nil when the route was not asked to avoid hard lefts. `tradeoff`: of the first route of the answer, passed only when that route is the
    /// selected one. `addedMinutes`: what the cards show between the first route and the fastest; nil: from the tradeoff.
    public init?(route: Route, tradeoff: LeftsTradeoff?, addedMinutes: Int? = nil) {
        guard let lefts = route.unlit_lefts else { return nil }
        let n = lefts.count
        clear = n == 0
        turns = lefts.prefix(Self.listed).map(Self.describe)
        if n > Self.listed { turns.append("and \(n - Self.listed) more") }
        let avoided = tradeoff.map { $0.chosen == "changed" ? $0.before - $0.after : 0 } ?? 0
        if avoided > 0, let t = tradeoff {
            let minutes = addedMinutes ?? Int((t.extra_s / 60).rounded())
            let cost = minutes > 0 ? "\(minutes) min longer" : "about the same time"
            title = "Avoids \(Self.count(avoided))" + (n > 0 ? ", \(n) left to make" : "") + " · " + cost
        } else {
            title = n == 0 ? "No hard left found on the map" : "\(Self.count(n)) on this route"
        }
        if n == 0 {
            text = "The map can miss a light or a turn, so look before every left."
            return
        }
        let why: String = switch tradeoff?.reason {
        case "over_cap": " Going round takes much longer."
        case "no_better_route": " No better way round was found."
        case "too_long": " Another way is not looked for on a trip this long."
        case "low_memory": " Not enough free memory to look for another way."
        default: ""
        }
        text = "The map shows no light \(n == 1 ? "there" : "at these"). Look for one, and for traffic from both directions." + why
    }

    static func count(_ n: Int) -> String { "\(n) hard \(n == 1 ? "left" : "lefts")" }

    static func describe(_ l: UnlitLeft) -> String {
        if l.u_turn {
            let road = l.road.isEmpty ? l.from_road : l.road
            return road.isEmpty ? "U-turn" : "U-turn on \(road)"
        }
        if !l.road.isEmpty && l.road != l.from_road { return "Left onto \(l.road)" }
        return l.from_road.isEmpty ? "A left turn" : "Left off \(l.from_road)"
    }
}
