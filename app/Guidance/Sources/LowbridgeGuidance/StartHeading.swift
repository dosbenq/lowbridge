/// The direction of travel to plan a route with, for a route that starts where the car is. Without it a route asked for on the
/// move can begin with a U-turn (LB-034). The engine treats it as a strong preference, not a rule.
public enum StartHeading {
    /// Faster than this is moving while navigating, as for a reroute.
    public static let navigating_mps = 1.0
    /// Before Start it takes more to count as driving: someone planning on foot keeps a free choice of direction.
    public static let planning_mps = 3.0
    /// An older fix says nothing about where the car is pointing now.
    public static let maxAge_s = 10.0

    public static func of(course_deg: Double, speed_mps: Double, age_s: Double, navigating: Bool) -> Double? {
        course_deg >= 0 && speed_mps > (navigating ? navigating_mps : planning_mps) && age_s < maxAge_s ? course_deg : nil
    }
}
