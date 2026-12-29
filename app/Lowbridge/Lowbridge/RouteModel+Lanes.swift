import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeRegions
import Observation
import QuartzCore

/// Lane estimate (LB-091) and lane stage (LB-068): fed from every fix. Split out of Routing.swift (NAV-16); no behaviour change.
extension RouteModel {
    // MARK: the header's lane line

    /// What to show about lanes now (app/Guidance `LaneCue`), for the same turn the header shows.
    var laneCue: LaneCue? {
        guard let r = route, let p = progress, !p.arrived, p.stopArrival == nil, !rerouting, !lostRoute,
              let next = NextTurns.of(r.maneuvers, step: p.step, toStep_m: p.toStep_m, endIsDestination: !routeIsPartial) else { return nil }
        return cues(r).cue(step: next.index, toStep_m: next.toTurn_m, remaining_m: p.remaining_m, speed_mps: speechSpeed ?? 0)
    }

    /// The sides with a lane that leaves or ends between the car and the next turn: nothing may send the driver into one.
    func trapSides(_ p: GuidanceProgress) -> Set<String> {
        guard let r = route,
              let next = NextTurns.of(r.maneuvers, step: p.step, toStep_m: p.toStep_m, endIsDestination: !routeIsPartial) else { return [] }
        return cues(r).trapSides(toStep_m: next.toTurn_m, remaining_m: p.remaining_m)
    }

    /// The turns of the route on screen that the driver takes all the time, for fewer and shorter prompts there. Empty when the
    /// setting is off or the driver is being coached.
    var knownTurns: Set<Int> {
        guard voice.settings.shortensKnownRoads, let r = route, let g = engine?.graph else { return [] }
        let clears = DrivingHistoryStore.shared.clears
        if let c = knownCache, c.route == routeID, c.clears == clears { return c.turns }
        let turns = KnownRoads.turns(r, graph: g, history: DrivingHistoryStore.shared.history)
        knownCache = (routeID, clears, turns)
        return turns
    }

    private func cues(_ r: Route) -> LaneCues {
        if let c = laneCues, c.route == routeID { return c.cues }
        let c = LaneCues(route: r)
        laneCues = (routeID, c)
        return c
    }

    // MARK: lane estimate (LB-091)

    /// Every fix: the lane estimator takes the fix's lateral offset, the anchors and lane-count changes the route gives, and the
    /// lane changes the motion source reports; motion is started and stopped where the route wants it.
    func feedLanes(_ loc: CLLocation, _ p: GuidanceProgress) {
        guard laneFeedOn, laneFeed != nil else { return }
        let t0 = CACurrentMediaTime()
        laneFeed?.fix(raw: GeoPoint(loc.coordinate), accuracy_m: loc.horizontalAccuracy, t: loc.timestamp.timeIntervalSinceReferenceDate, progress: p)
        publishLane()
        laneMotion.setSpeed(loc.speed)
        syncLaneMotion()
        let ms = (CACurrentMediaTime() - t0) * 1000
        laneCost.n += 1; laneCost.sum += ms; laneCost.max = max(laneCost.max, ms)
        if laneCost.n == 30 {  // every 30 fixes: the main-thread cost of the whole lane feed, `LANE_FEED_COST`
            NSLog("LANE_FEED_COST 30 fixes avg %.3f ms max %.3f ms (estimator %.3f ms avg)", laneCost.sum / 30, laneCost.max,
                  (laneFeed.map { $0.cost.seconds / Double(max($0.cost.fixes, 1)) } ?? 0) * 1000)
            laneCost = (0, 0, 0)
        }
    }

    /// A lane change from the phone's motion (real, `LaneMotion`, or the simulator's synthetic one, `SimDrive`).
    func laneChanged(_ e: LaneChangeDetector.Event) {
        guard navigating, laneFeedOn else { return }
        laneFeed?.laneChange(e)
        publishLane()
        refreshLaneStage()
    }

    func publishLane() {
        let e = laneFeed?.estimate
        if e?.lane != laneEstimate?.lane || Int(((e?.confidence ?? -1) * 100).rounded()) != Int(((laneEstimate?.confidence ?? -1) * 100).rounded()) {
            laneEstimate = e
            if SimDrive.shared.active, let e, let p = progress {  // `LANE_ESTIMATE`: the simulated drive's lane estimate over the route, for the stats in results/m8/LB-091.md
                NSLog("LANE_ESTIMATE to_end %.0f m lane %@ confidence %.2f", p.remaining_m, e.lane.map(String.init) ?? "unknown", e.confidence)
            }
        }
    }

    /// The stage under the 80% rule: the debug override if given, else the estimate's confidence (nil: unknown, no lanes).
    func refreshLaneStage() {
        guard let p = progress else { return }
        let stage = lanePlanner?.state(remaining_m: p.remaining_m, confidence: laneConfidence ?? laneEstimate?.confidence)
        if stage != laneStage { laneStage = stage }
    }

    /// Motion only while guiding through a lane stretch, and never with a simulated drive (its source is synthetic) or the record
    /// mode on (it samples the sensors itself and reports its lane changes here).
    func syncLaneMotion() {
        let want = navigating && laneFeedOn && !SimDrive.shared.active && !MotionRecorder.shared.recording
            && progress.map { laneFeed?.wantsMotion(remaining_m: $0.remaining_m) ?? false } == true
        if want {
            if laneMotion.onChange == nil { laneMotion.onChange = { [weak self] e in self?.laneChanged(e) } }
            laneMotion.start()
        } else { laneMotion.stop() }
    }

    /// Whether the simulated drive should make motion now (the same rule, for `SimDrive`).
    var laneWantsMotion: Bool { navigating && laneFeedOn && progress.map { laneFeed?.wantsMotion(remaining_m: $0.remaining_m) ?? false } == true }
    /// Whether lane changes can be seen on this drive: a real gyroscope, or the simulated drive's synthetic one. Without it the
    /// feed stays unsure (it does not claim a lane from the GPS offset alone).
    func setLaneMotionSeen(_ on: Bool) { rebuildLaneFeed(hasMotion: on) }

    func rebuildLaneFeed(hasMotion: Bool) {
        laneFeed = route.map { LaneFeed(route: $0, hasMotion: hasMotion) }
        laneEstimate = nil
    }
}
