/// What the route screen says when the end of a route was changed to arrive on the destination's side of the road (engine docs/interfaces/curb-side.md).
public enum CurbArrivalNote {
    public static func text(extra_s: Double) -> String {
        let minutes = Int((extra_s / 60).rounded())
        return "Arrives on your side of the street · " + (minutes > 0 ? "\(minutes) min longer" : "about the same time")
    }
}
