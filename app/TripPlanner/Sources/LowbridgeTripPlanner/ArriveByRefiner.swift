// Arrive-by: find the departure that makes the trip end `stops * dwell + buffer` before the deadline (NAV-22, NAV-25). Moved out of
// `RouteModel.refineArriveBy` (NAV-25b) so the sequence of deadline changes and late writes can be tested.
import Foundation
import LowbridgeEngine

public enum ArriveByOutcome: Equatable {
    /// The request was replaced while this ran: nothing was written.
    case superseded
    /// The first route's departure was already right.
    case guessRight(departure: Date)
    case solved(RouteChoice.ArriveBy)
    /// The solver got no answer (a request failed).
    case unsolved
}

public enum ArriveByRefiner {
    /// The time the car should be at the destination for `deadline`: earlier by the stop time and the solver's buffer.
    public static func target(deadline: Date, stops: Int, driveS: Double, config: SolverConfig = SolverConfig()) -> Date {
        deadline.addingTimeInterval(-(config.dwellMin * 60 * Double(stops)) - config.bufferS(driveS: driveS))
    }

    /// - `generation`: the override's generation when this request began (see `DepartureOverride`).
    /// - `isCurrent`: false once a newer request replaced this one.
    /// - `duration`: the trip's seconds when leaving at the given departure (nil: no answer).
    public static func refine(override ov: DepartureOverride, generation: Int, deadline: Date, stops: Int, firstDuration: Double, now: Date,
                              config: SolverConfig = SolverConfig(), isCurrent: @escaping () -> Bool = { true },
                              duration: (Date) async -> Double?) async -> ArriveByOutcome {
        guard isCurrent(), generation == ov.generation else { return .superseded }  // a replaced request writes nothing
        let arrival = target(deadline: deadline, stops: stops, driveS: firstDuration, config: config)
        let used = ov.departure(now: now) ?? now
        let wanted = max(arrival.addingTimeInterval(-firstDuration), now)
        ov.setExplicit(used, hint: firstDuration, generation: generation)
        if abs(wanted.timeIntervalSince(used)) <= 120 { return .guessRight(departure: wanted) }
        let result = await RouteChoice.solveArriveBy(arrival: arrival, now: now, firstGuess_s: firstDuration) { dep in
            guard isCurrent() else { return nil }  // checked before the write, not after
            ov.setExplicit(dep, generation: generation)
            let d = await duration(dep)
            return isCurrent() ? d : nil  // a superseded request's answer is dropped
        }
        guard isCurrent(), generation == ov.generation else { return .superseded }
        guard let res = result else { return .unsolved }
        ov.setExplicit(res.departure, hint: res.duration_s, generation: generation)
        return .solved(res)
    }
}
