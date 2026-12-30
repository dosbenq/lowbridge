/// What may stand under the driving header at once. One rule in one place, so that a new card cannot quietly stack on the
/// others: one card, and under it a slim line for every warning the card would otherwise hide. No warning is ever dropped
/// for room; coaching words give way first (interface-next).
///
/// Outside this rule: a vehicle limit that is tight or exceeded always shows, above the card. Off the route nothing else
/// shows, because cards, lanes and signs belong to the route that was left.
public enum DriveSlot {
    /// Most important first. The first one wanted gets the card.
    public enum Card: Int, CaseIterable, Comparable, Sendable {
        case setOff       // the start of a drive: which way to set off (SetOff)
        case checks       // coached: where to look, now
        case moveLanes    // act now
        case coach        // coached: what to do with the car
        case slowDown     // speed camera, saved police spot, lower limit
        case warning      // curve, rail crossing, school zone, stop sign, hazard
        case fasterRoute  // an offer: something to read and answer, and gone in seconds
        case weather      // weather or sun glare ahead: it can wait for the offer to go
        case signal       // the next traffic light
        public static func < (a: Card, b: Card) -> Bool { a.rawValue < b.rawValue }
    }

    /// The cards that may move to a slim line while another card has the slot.
    public static let lineCards: Set<Card> = [.slowDown, .warning, .weather]
    /// An offer needs this long before the next turn, and never less than `offerClear_m`.
    public static let offerClear_s = 30.0, offerClear_m = 500.0

    public struct Shown: Equatable, Sendable {
        public var card: Card?
        public var lines: [Card]
        public init(card: Card? = nil, lines: [Card] = []) { self.card = card; self.lines = lines }
    }

    /// `lookUp`: the "Look for" line is in the header, so the turn is close and the light there needs no row of its own.
    /// `warningStays`: the road warning is one that keeps a line under a card (`RoadWarning.Kind.staysWithCards`); a minor
    /// one waits under a card. `others`: road warnings due besides the one in `wanted`, each with a line of its own.
    public static func pick(_ wanted: Set<Card>, toTurn_m: Double, speed_mps: Double, lookUp: Bool, offRoute: Bool, warningStays: Bool = true,
                            others: Int = 0) -> Shown {
        guard !offRoute else { return Shown() }
        var may = wanted
        if lookUp || toTurn_m <= max(offerClear_m, speed_mps * offerClear_s) { may.remove(.fasterRoute) }
        if lookUp { may.remove(.signal) }
        guard var card = may.min() else { return Shown() }
        let under = warningStays ? lineCards : lineCards.subtracting([.warning])
        // two or more warnings and a coach's words: the words give way (the numbered checks and the lane move are actions)
        if card == .coach && may.intersection(under).count + others >= 2 {
            may.remove(.coach)
            if let next = may.min() { card = next }
        }
        // an offer is read and answered in seconds: the only thing under its rank, the weather, waits for it
        return Shown(card: card, lines: card == .fasterRoute ? [] : may.intersection(under).subtracting([card]).sorted())
    }
}
