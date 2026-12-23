// What the trip sheet shows where the times go (NAV-25c): the times themselves, "updating" while a route is being made, or an honest
// "could not be worked out" when no schedule is coming (the request failed). Placeholders used to stay for good after a failed request.
import Foundation

public enum TripTimesState: Equatable {
    /// A schedule is on screen.
    case ready
    /// No schedule yet, and one can still arrive: a request is running, or the route on screen belongs to the stops before an edit.
    case updating
    /// No schedule and none is coming: nothing is running and there is no route, or the last request ended in an error.
    case unavailable

    public static func of(hasSchedule: Bool, busy: Bool, hasRoute: Bool, hasError: Bool) -> TripTimesState {
        if hasSchedule { return .ready }
        if busy { return .updating }
        if hasError || !hasRoute { return .unavailable }
        return .updating  // not busy for a moment between an edit and its request starting
    }
}
