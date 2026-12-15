import CarPlay
import LowbridgeEngine

/// Turns route maneuvers into CarPlay guidance. Today it is driven once from the route response (the upcoming
/// maneuver is the first after `depart`, as on the phone); live guidance (LB-027) calls `update` on every fix.
@MainActor
final class GuidanceAdapter {
    /// One maneuver as CarPlay needs it. Lanes follow docs/interfaces/route.md `lane_guidance` (empty without lane data).
    struct Step {
        var type: String, modifier: String?, roundaboutExit: Int?
        var instruction: String, road: String, exitRef: String
        var distance_m: Double, duration_s: Double  // from this step to the next one
        var turnAngle: Double                        // degrees, -180...180, + is right
        var lanes: [Lane] = []
        struct Lane { var indications: [String], valid: Bool, preferred: Bool, active: String? }
    }

    let session: CPNavigationSession
    private let steps: [Step]
    private let maneuvers: [CPManeuver]
    private var lanes: [NSObject?] = []  // CPLaneGuidance (iOS 17.4+); linkedLaneGuidance is `assign`, so kept here

    init(session: CPNavigationSession, steps: [Step]) {
        self.session = session
        self.steps = steps
        maneuvers = steps.indices.map { i in Self.maneuver(steps[i], approach: i > 0 ? steps[i - 1] : nil) }
        if #available(iOS 18.0, *) {
            lanes = steps.map(Self.laneGuidance)
            let all = lanes.compactMap { $0 as? CPLaneGuidance }
            for (m, g) in zip(maneuvers, lanes) { if let g = g as? CPLaneGuidance { m.linkedLaneGuidance = g } }
            session.add(all)
        }
        if #available(iOS 17.4, *) { session.add(maneuvers) }  // metadata for the car's cluster / HUD
    }

    /// `step`: index of the upcoming maneuver; `toStep_m` / `toStep_s`: distance and time to reach it;
    /// `remaining_m` / `remaining_s`: to the destination. Returns the trip estimates for the map template.
    @discardableResult
    func update(step: Int, toStep_m: Double, toStep_s: Double, remaining_m: Double, remaining_s: Double) -> CPTravelEstimates {
        let i = min(max(step, 0), maneuvers.count - 1)
        session.upcomingManeuvers = Array(maneuvers[i..<min(i + 2, maneuvers.count)])
        session.updateEstimates(Self.estimates(toStep_m, toStep_s), for: maneuvers[i])
        if #available(iOS 17.4, *) {
            session.maneuverState = toStep_m < 60 ? .execute : toStep_m < 400 ? .prepare : .continue
            session.currentRoadNameVariants = i > 0 && !steps[i - 1].road.isEmpty ? [steps[i - 1].road] : []
            if #available(iOS 18.0, *) { session.currentLaneGuidance = lanes[i] as? CPLaneGuidance }
        }
        return Self.estimates(remaining_m, remaining_s)
    }

    /// Guidance at the start of the route: the first maneuver after `depart` is next.
    func start(distance_m: Double, duration_s: Double) -> CPTravelEstimates {
        let first = steps.first
        return update(step: steps.count > 1 ? 1 : 0, toStep_m: first?.distance_m ?? 0, toStep_s: first?.duration_s ?? 0,
                      remaining_m: distance_m, remaining_s: duration_s)
    }

    // MARK: mapping

    static func estimates(_ m: Double, _ s: Double) -> CPTravelEstimates {
        let d = Measurement(value: m, unit: UnitLength.meters)  // US units, like the phone
        return CPTravelEstimates(distanceRemaining: m < 160 ? d.converted(to: .feet) : d.converted(to: .miles), timeRemaining: s)
    }

    /// `approach`: the step before, whose distance and time lead to this maneuver.
    private static func maneuver(_ s: Step, approach: Step?) -> CPManeuver {
        let m = CPManeuver()
        m.instructionVariants = [s.instruction] + (s.road.isEmpty ? [] : [s.road])
        m.symbolImage = UIImage(systemName: symbol(s), withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .semibold))
        m.initialTravelEstimates = estimates(approach?.distance_m ?? 0, approach?.duration_s ?? 0)
        if #available(iOS 17.4, *) {
            m.maneuverType = type(s)
            m.trafficSide = .right
            m.junctionType = s.type == "roundabout" ? .roundabout : .intersection
            let exit = Measurement(value: s.turnAngle, unit: UnitAngle.degrees)
            m.junctionExitAngle = exit
            m.junctionElementAngles = [exit]
            if !s.exitRef.isEmpty { m.highwayExitLabel = s.exitRef }
            if !s.road.isEmpty { m.roadFollowingManeuverVariants = [s.road] }
        }
        return m
    }

    @available(iOS 18.0, *)
    private static func laneGuidance(_ s: Step) -> CPLaneGuidance? {
        guard !s.lanes.isEmpty else { return nil }
        let g = CPLaneGuidance()
        g.instructionVariants = [s.instruction]
        g.lanes = s.lanes.map { l in
            let angles = l.indications.map { Measurement(value: angle[$0] ?? 0, unit: UnitAngle.degrees) }
            guard l.valid, let a = l.active else { return CPLane(angles: angles) }
            return CPLane(angles: angles, highlightedAngle: Measurement(value: angle[a] ?? 0, unit: .degrees), isPreferred: l.preferred)
        }
        return g
    }

    /// route.md lane indications as angles (degrees, + is right).
    private static let angle: [String: Double] = [
        "through": 0, "none": 0, "slight_right": 45, "right": 90, "sharp_right": 135, "slight_left": -45, "left": -90,
        "sharp_left": -135, "reverse": -180, "merge_to_left": -30, "merge_to_right": 30,
    ]

    private static func side(_ mod: String?) -> Int { mod?.contains("left") == true ? -1 : mod?.contains("right") == true ? 1 : 0 }

    @available(iOS 17.4, *)
    private static func type(_ s: Step) -> CPManeuverType {
        switch s.type {
        case "depart": return .startRoute
        case "arrive", "arrive_waypoint": return .arriveAtDestination
        case "u_turn": return .uTurn
        case "on_ramp": return .onRamp
        case "off_ramp": return side(s.modifier) < 0 ? .highwayOffRampLeft : .highwayOffRampRight
        case "roundabout":
            guard let n = s.roundaboutExit, (1...19).contains(n) else { return .enterRoundabout }
            return CPManeuverType(rawValue: CPManeuverType.roundaboutExit1.rawValue + UInt(n - 1)) ?? .enterRoundabout
        case "fork", "keep", "merge": return [.keepLeft, .followRoad, .keepRight][side(s.modifier) + 1]
        case "continue": return .followRoad
        default:
            switch s.modifier {
            case "sharp_left": return .sharpLeftTurn
            case "left": return .leftTurn
            case "slight_left": return .slightLeftTurn
            case "slight_right": return .slightRightTurn
            case "right": return .rightTurn
            case "sharp_right": return .sharpRightTurn
            case "uturn": return .uTurn
            default: return .straightAhead
            }
        }
    }

    private static func symbol(_ s: Step) -> String {
        switch (s.type, s.modifier ?? "") {
        case ("depart", _): return "location.north.fill"
        case ("arrive", _), ("arrive_waypoint", _): return "flag.checkered"
        case ("roundabout", _): return "arrow.trianglehead.counterclockwise"
        case ("u_turn", _), (_, "uturn"): return "arrow.uturn.left"
        case ("fork", _), ("keep", _): return side(s.modifier) < 0 ? "arrow.up.left" : "arrow.up.right"
        case (_, "slight_left"): return "arrow.up.left"
        case (_, "slight_right"): return "arrow.up.right"
        case (_, let m) where m.contains("left"): return "arrow.turn.up.left"
        case (_, let m) where m.contains("right"): return "arrow.turn.up.right"
        default: return "arrow.up"
        }
    }
}

extension GuidanceAdapter.Step {
    init(_ m: Maneuver) {
        var turn = (m.bearing_after_deg - m.bearing_before_deg).truncatingRemainder(dividingBy: 360)
        if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
        self.init(type: m.type, modifier: m.modifier, roundaboutExit: m.roundabout_exit, instruction: m.instruction,
                  road: m.road, exitRef: m.exit_ref,
                  distance_m: m.distance_m, duration_s: m.duration_s, turnAngle: turn,
                  lanes: (m.lane_guidance?.lanes ?? []).map { .init(indications: $0.indications, valid: $0.valid, preferred: $0.preferred, active: $0.active_indication) })
    }
}
