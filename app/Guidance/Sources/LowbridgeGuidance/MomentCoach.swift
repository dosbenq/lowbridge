import Foundation

/// When a coached driver hears and sees `CoachScript`. At each hard moment, in this order:
/// - get ready, about 9 s before (exits, merges and splits 14 s): what to do with the car. It takes the place of the last turn prompt.
/// - look, about 5 s before (7 s): where to look. It matters most, so it goes ahead of anything else.
/// - standing: one line if the car is waiting there.
/// - on track, a sound once the turn is behind the car.
/// Nothing is said in the turn itself. A line that finds no room is dropped, never said late.
/// `DriverLevel.newToUS` hears only what is different in the US, and its turn prompts stay as they are. Proficient hears nothing here.
public struct MomentCoach {
    public var level = DriverLevel.proficient
    /// Turn prompts are not spoken ("Alerts only"): lines about turns are not either. Their sounds and cards stay.
    public var alertsOnly = false

    /// One thing to play, say and show. The app plays `sound`, then says `line`.
    public struct Cue: Equatable {
        public enum Beat: String { case ready, look, standing, moving, light, lane, onTrack }
        public var beat: Beat
        public var sound: CoachSound?
        public var line: String?
        /// The checks `line` names, in order: each is lit, and its side sounded, as its words come up.
        public var checks: [CoachCheck] = []
        public var d_m = 0.0
    }
    public struct Output: Equatable {
        public var cue: Cue?
        /// The turn prompt to speak now: this fix's, or an earlier one that had to wait.
        public var plan: SpokenPrompt?
    }

    /// The card to show, and the stretch of the route to slow down on (metres from its start).
    public private(set) var card: CoachCard?
    public private(set) var slowZone: ClosedRange<Double>?

    public static let readyBefore_s = 9.0, lookBefore_s = 5.0, earlyReady_s = 14.0, earlyLook_s = 7.0
    public static let lightsApart_s = 20.0      // between the sounds of two lights driven straight through
    public static let samePlace_s = 25.0        // a reroute just before a place does not say it again; coming back round the block does
    public static let planWaits_s = 6.0, distanceWaits_s = 3.0  // a prompt that names a distance is soon wrong
    public static let missedCard_s = 4.5
    public static let shoulderFresh_s = 10.0    // a lane move this soon after "mirror, shoulder" does not say it again
    static let standing_mps = 0.7, moving_mps = 1.5
    static let wordsPerSecond = 2.5

    private struct Done { var ready = false, ordered = false, look = false, standing = false, moving = false, told = false, passed = false }
    private var route = -1
    private var moments: [DriveMoment] = []
    private var scripts: [CoachScript] = []
    private var done: [Done] = []
    private var toldAt: [String: Double] = [:]  // when each place was last told, across routes
    private var lightSaid = false, lastLight = -1e9
    private typealias Pending = (prompt: SpokenPrompt, step: Int?, until: Double)
    private var pending: Pending?
    private var shown: Int?                     // the moment `card` belongs to
    private var passed: (index: Int, at: Double)?
    private var laneTold: (step: Int, n: Int)?, laneLook: CoachSide?
    private var shoulderSaid: (side: CoachSide, at: Double)?
    private var missedUntil = -1e9, off = false

    public init() {}

    /// On every fix, before `update`: takes up a new route (a reroute too). `moments` is worked out only then.
    public mutating func follow(route: Int, now: Double, moments make: @autoclosure () -> [DriveMoment]) {
        guard self.route != route else { return }
        self.route = route; off = false
        let ms = make()
        moments = ms; scripts = ms.map(CoachScript.init)
        done = ms.map { m in
            var d = Done()
            if let t = toldAt[m.place], now - t < Self.samePlace_s { d.ready = true; d.look = true; d.standing = true; d.moving = true }
            return d
        }
        pending = nil; passed = nil; laneTold = nil; laneLook = nil; clear()
    }

    /// The car left the route, on every fix until it is back or the new route lands: nothing about the old one is said any more.
    /// `missed`: say so on a card, kept for `missedCard_s` even if the new route comes at once.
    public mutating func offRoute(missed: Bool, now: Double) {
        off = true; pending = nil; passed = nil; laneLook = nil
        if missed, level == .beginner { missedUntil = now + Self.missedCard_s; card = CoachScript.missedCard }
        takeDownMissed(now); clear()
    }
    /// The car is on the route again without a new one.
    public mutating func backOnRoute() { off = false }
    private mutating func takeDownMissed(_ now: Double) { if card == CoachScript.missedCard, now >= missedUntil { card = nil } }

    /// Navigation ended.
    public mutating func reset() { let l = level, a = alertsOnly; self = MomentCoach(); level = l; alertsOnly = a }

    private mutating func clear() { slowZone = nil; shown = nil; if card != CoachScript.missedCard { card = nil } }

    private func seconds(_ s: String?) -> Double { s.map { Double($0.split(separator: " ").count) / Self.wordsPerSecond + 0.45 } ?? 0.6 }

    private func lead(_ i: Int, _ pace: Double) -> (ready: Double, look: Double) {
        moments[i].early ? (min(max(pace * Self.earlyReady_s, 120), 480), max(pace * Self.earlyLook_s, 60))
            : (min(max(pace * Self.readyBefore_s, 55), 260), max(pace * Self.lookBefore_s, 30))
    }

    /// Seconds until the next line is due: other voices (road warnings, the arrival) keep out of its way.
    public func roomBefore(traveled_m t: Double, speed_mps v: Double) -> Double {
        guard level == .beginner else { return .infinity }
        let pace = max(v, 5)
        return moments.indices.lazy.filter { moments[$0].at_m - t > 1 }.prefix(4).compactMap { i -> Double? in
            let l = lead(i, pace), ahead = moments[i].at_m - t
            if !done[i].ready, scripts[i].ready?.line != nil { return max(ahead - l.ready, 0) / pace }
            if !done[i].look, !scripts[i].look.isEmpty { return max(ahead - l.look, 0) / pace }
            return nil
        }.min() ?? .infinity
    }

    /// Once per fix. `plan`: what the turn voice would say on this fix (`VoicePrompter.guide`), for maneuver `planStep`; `arrival`: it is
    /// the arrival, which nothing holds back. `speaking`: something is being said. `offset_m`: how far the car is from the route's line.
    /// `lanesToMove`: as `LaneMove.lanes`, nil when the lane is not known.
    public mutating func update(traveled_m t: Double, speed_mps v: Double, now: Double, speaking: Bool, plan: SpokenPrompt? = nil, planStep: Int? = nil,
                                arrival: Bool = false, step: Int = 0, offset_m: Double = 0, lanesToMove: Int? = nil) -> Output {
        guard level.coaches else { return Output(plan: plan) }  // Proficient: guidance exactly as it is
        let beginner = level == .beginner, pace = max(v, 5)
        takeDownMissed(now)
        guard !off else { return Output() }
        pass(t, now)
        var out = Output()
        // The turn voice. Its last prompt at a moment is the "get ready" beat's job; the rest waits for a gap.
        if let plan {
            if !beginner || arrival { out.plan = plan }
            else if !(replaces(plan, step: planStep)) { pending = (plan, planStep, now + (plan.text.hasPrefix("In ") ? Self.distanceWaits_s : Self.planWaits_s)) }
        }
        let free = !speaking && out.plan == nil
        let ahead = moments.indices.filter { moments[$0].at_m - t > 1 }
        out.cue = beginner ? beat(ahead, t, v, pace, now, free) ?? lane(ahead, t, pace, now, free, step, lanesToMove) ?? onTrack(ahead, t, v, pace, now, free, offset_m)
            : usOnly(ahead, t, v, pace, now, free)
        if let p = pending {
            if now > p.until || told(p) { pending = nil }
            else if out.cue == nil, free, roomBefore(traveled_m: t, speed_mps: v) > seconds(p.prompt.text) { out.plan = p.prompt; pending = nil }
        }
        return out
    }

    /// "Turn right onto Main Street" at the turn is said by "get ready"; "In 800 feet, …", "Head north …" and "Continue on …" are not.
    private func replaces(_ p: SpokenPrompt, step: Int?) -> Bool {
        guard let step, moments.contains(where: { $0.step == step }) else { return false }
        return !["In ", "Continue", "Head"].contains { p.text.hasPrefix($0) }
    }

    /// "In 800 feet, merge onto …" after "Merging soon" is old news.
    private func told(_ p: Pending) -> Bool { p.prompt.text.hasPrefix("In ") && moments.indices.contains { moments[$0].step != nil && moments[$0].step == p.step && done[$0].ordered } }

    /// Takes down the card of a moment that is behind the car.
    private mutating func pass(_ t: Double, _ now: Double) {
        for i in moments.indices where moments[i].step != nil && done[i].told && moments[i].at_m - t < 0 && moments[i].at_m - t > -400 && !done[i].passed {
            passed = (i, now); done[i].passed = true
        }
        if let i = shown, moments[i].at_m - t < -5 { clear() }
    }

    private mutating func tell(_ i: Int, _ now: Double) { done[i].told = true; toldAt[moments[i].place] = now }
    private mutating func show(_ i: Int, _ c: CoachCard?) { card = c; shown = i }
    private func audible(_ i: Int, _ line: String?) -> String? { alertsOnly && moments[i].step != nil ? nil : line }

    // MARK: Beginner

    /// One place at a time: "Keep left at the split" is not said, or shown, while the right-hand exit before it is still ahead. If that
    /// leaves no room for "get ready", the look line starts with the way to go.
    private func waits(_ i: Int, _ ahead: [Int]) -> Bool { ahead.contains { $0 < i && ![.light, .bump].contains(moments[$0].kind) } }

    private mutating func beat(_ ahead: [Int], _ t: Double, _ v: Double, _ pace: Double, _ now: Double, _ free: Bool) -> Cue? {
        // where to look first: it is the line that matters most
        if let i = ahead.first(where: { !done[$0].look && !scripts[$0].look.isEmpty && moments[$0].at_m - t <= lead($0, pace).look }), !waits(i, ahead) {
            let d = moments[i].at_m - t
            if free { return look(i, d, now) }
            if d / pace < 1.2, v >= Self.moving_mps { done[i].look = true }  // too late to be useful
            return nil
        }
        if let i = ahead.first, let c = standing(i, t, v, now, free) { return c }
        guard let i = ahead.first(where: { !done[$0].ready && moments[$0].at_m - t <= lead($0, pace).ready }), !waits(i, ahead) else { return nil }
        let d = moments[i].at_m - t
        if moments[i].kind == .light { return light(i, d, now, free) }
        guard let r = scripts[i].ready else { done[i].ready = true; return nil }
        let room = scripts[i].look.isEmpty ? d / pace : (d - lead(i, pace).look) / pace
        if free, r.line == nil || room >= seconds(r.line) * 0.6 {
            done[i].ready = true; done[i].ordered = true; tell(i, now); show(i, r.card)
            if moments[i].slows { slowZone = t...moments[i].at_m }
            return Cue(beat: .ready, sound: r.sound, line: audible(i, r.line), d_m: d)
        }
        if room < 1 { done[i].ready = true }
        return nil
    }

    private mutating func look(_ i: Int, _ d: Double, _ now: Double) -> Cue {
        // Two turns close together leave no room for "get ready": the look line then says which way first.
        let order = done[i].ordered || level != .beginner ? nil : scripts[i].order, checks = scripts[i].look
        done[i].look = true; done[i].ready = true; tell(i, now)
        laneLook = nil  // the same mirror check, or a nearer thing to look at
        if checks == CoachScript.shoulder(checks[0].side) { shoulderSaid = (checks[0].side, now) }
        show(i, .checks(checks, scripts[i].picture))
        if slowZone == nil, level == .beginner, moments[i].slows { slowZone = (moments[i].at_m - d)...moments[i].at_m }
        return Cue(beat: .look, sound: checks[0].side.sound, line: audible(i, ([order].compactMap { $0 } + checks.map(\.words)).joined(separator: " ")), checks: checks, d_m: d)
    }

    /// A light the car drives straight through: said once a trip, then a sound, and not at every light of a busy street.
    private mutating func light(_ i: Int, _ d: Double, _ now: Double, _ free: Bool) -> Cue? {
        guard free else { return nil }
        done[i].ready = true
        if !lightSaid { lightSaid = true; lastLight = now; return Cue(beat: .light, sound: .lookBoth, line: CoachScript.firstLight, d_m: d) }
        guard now - lastLight > Self.lightsApart_s else { return nil }
        lastLight = now
        return Cue(beat: .light, sound: .lookBoth, d_m: d)
    }

    /// Waiting at the light or the line: one line. As the car starts to move, where to look once more, as sounds.
    private mutating func standing(_ i: Int, _ t: Double, _ v: Double, _ now: Double, _ free: Bool) -> Cue? {
        guard let s = scripts[i].standing else { return nil }
        let d = moments[i].at_m - t
        if v < Self.standing_mps, !done[i].standing, free, d <= (moments[i].control == .light ? 60 : 35) {
            let order = done[i].ordered || done[i].look || level != .beginner ? nil : scripts[i].order  // nothing was said of this turn yet
            done[i].standing = true; done[i].ordered = true; tell(i, now); show(i, s.card)
            return Cue(beat: .standing, sound: s.checks.first?.side.sound, line: audible(i, [order, s.line].compactMap { $0 }.joined(separator: " ")), checks: s.checks, d_m: d)
        }
        if v > Self.moving_mps, done[i].standing, !done[i].moving, s.checks.isEmpty, level == .beginner, shown == i, free {
            done[i].moving = true
            show(i, .checks(scripts[i].look, scripts[i].picture))
            return Cue(beat: .moving, sound: scripts[i].look[0].side.sound, checks: scripts[i].look, d_m: d)
        }
        return nil
    }

    /// Over one lane or more, once for each maneuver and side, then where to look. Not when the next moment is close.
    private mutating func lane(_ ahead: [Int], _ t: Double, _ pace: Double, _ now: Double, _ free: Bool, _ step: Int, _ n: Int?) -> Cue? {
        if let side = laneLook, free {
            laneLook = nil
            let checks = CoachScript.shoulder(side)
            return Cue(beat: .lane, sound: side.sound, line: alertsOnly ? nil : checks.map(\.words).joined(separator: " "), checks: checks)
        }
        guard let n, n != 0, free, laneTold.map({ $0.step != step || ($0.n > 0) != (n > 0) }) ?? true, roomBefore(traveled_m: t, speed_mps: pace) > 5 else { return nil }
        let side: CoachSide = n > 0 ? .right : .left
        let justSaid = shoulderSaid.map { $0.side == side && now - $0.at < Self.shoulderFresh_s } ?? false
        laneTold = (step, n); laneLook = justSaid ? nil : side
        return Cue(beat: .lane, sound: .ready, line: alertsOnly ? nil : CoachScript.laneMove(n))
    }

    /// The turn is behind the car and it is on the route's line. An exit is told apart from the highway only farther on.
    private mutating func onTrack(_ ahead: [Int], _ t: Double, _ v: Double, _ pace: Double, _ now: Double, _ free: Bool, _ offset_m: Double) -> Cue? {
        guard let p = passed else { return nil }
        let m = moments[p.index], by = t - m.at_m
        guard now - p.at < 20 else { passed = nil; return nil }
        guard free, by >= (m.early || m.kind == .ramp ? 180 : 25), now - p.at >= 2, v > 2, offset_m < 15 else { return nil }
        passed = nil
        return roomBefore(traveled_m: t, speed_mps: v) > 1.5 ? Cue(beat: .onTrack, sound: .onTrack) : nil
    }

    // MARK: New to US driving

    /// Right on red, a plain green left, and all-way stops. The turn voice speaks as usual, so these fit around it.
    private mutating func usOnly(_ ahead: [Int], _ t: Double, _ v: Double, _ pace: Double, _ now: Double, _ free: Bool) -> Cue? {
        guard let i = ahead.first(where: { moments[$0].control != .none || moments[$0].kind == .light }), free else { return nil }
        let d = moments[i].at_m - t
        if moments[i].control == .allWay {
            guard !done[i].look, d <= lead(i, pace).look else { return nil }
            return look(i, d, now)
        }
        return moments[i].control == .light && moments[i].kind == .turn ? standing(i, t, v, now, free) : nil
    }
}
