import Foundation

// Drive history: what one drive was (`DriveRecord`) and how fixes become drives (`DriveRecorder`). Plain values and a clock the
// caller passes, so `swift test` covers it on Linux; the app's `DriveLogStore` only feeds it fixes and saves what it returns.
// Nothing here leaves the device: see PRIVACY.md.

/// One believed fix, as the recorder sees it. `time` is seconds since 1970.
public struct DriveSample: Equatable, Sendable {
    public var time: Double, lat: Double, lon: Double
    public var speed_mps: Double?     // nil: the phone gave none
    public var accuracy_m: Double
    /// The speed above which the car counts as over the limit here: the posted limit plus the driver's margin. nil when no limit
    /// is posted (one carried forward from the last sign is not passed in).
    public var limit_mps: Double?
    public init(time: Double, lat: Double, lon: Double, speed_mps: Double?, accuracy_m: Double, limit_mps: Double? = nil) {
        self.time = time; self.lat = lat; self.lon = lon; self.speed_mps = speed_mps; self.accuracy_m = accuracy_m; self.limit_mps = limit_mps
    }
}

/// What the driver says a drive was for. Guessed as `commute` between saved Home and Work, else `personal`; the driver can change it.
public enum DrivePurpose: String, Codable, CaseIterable, Sendable {
    case personal, commute, work, notDriving
    public var title: String {
        switch self {
        case .personal: "Personal"
        case .commute: "Commute"
        case .work: "Work"
        case .notDriving: "I wasn't driving"
        }
    }
}

/// Where a drive began or ended. `saved` is "home" or "work" when it is one of those saved places.
public struct DriveEnd: Codable, Equatable, Sendable {
    public var lat: Double, lon: Double
    public var name: String?
    public var saved: String?
    public init(lat: Double, lon: Double, name: String? = nil, saved: String? = nil) { self.lat = lat; self.lon = lon; self.name = name; self.saved = saved }
}

/// A stop of a few minutes inside a drive (a pick-up, a petrol station).
public struct DriveStop: Codable, Equatable, Sendable {
    public var lat: Double, lon: Double
    public var at: Double, duration_s: Double
    public init(lat: Double, lon: Double, at: Double, duration_s: Double) { self.lat = lat; self.lon = lon; self.at = at; self.duration_s = duration_s }
}

public struct DriveRecord: Codable, Equatable, Identifiable, Sendable {
    public var version = 1
    public var id: String
    public var start: Double, end: Double           // seconds since 1970
    public var distance_m = 0.0
    public var stopped_s = 0.0                      // the sum of `stops`
    public var slow_s = 0.0                         // crawling or briefly standing: traffic, lights
    public var top_mps = 0.0
    public var over_s = 0.0                         // over the posted limit by the driver's margin
    public var limitKnown_s = 0.0                   // time the limit was known while moving: what `over_s` is out of
    public var stops: [DriveStop] = []
    public var line = ""                            // encoded polyline (`DriveLine`)
    public var from: DriveEnd, to: DriveEnd
    public var purpose = DrivePurpose.personal
    public var purposeByDriver = false

    public init(id: String, start: Double, end: Double, from: DriveEnd, to: DriveEnd) { self.id = id; self.start = start; self.end = end; self.from = from; self.to = to }

    public var duration_s: Double { max(end - start, 0) }
    /// The time on the road: the whole drive less its longer stops.
    public var driving_s: Double { max(duration_s - stopped_s, 0) }
    public var average_mps: Double { driving_s > 0 ? distance_m / driving_s : 0 }

    /// Fills the guess from the two ends; a purpose the driver chose stays.
    public mutating func guessPurpose() {
        guard !purposeByDriver else { return }
        purpose = Set([from.saved, to.saved].compactMap { $0 }) == ["home", "work"] ? .commute : .personal
    }
}

/// Turns a stream of fixes into drives.
///
/// A drive counts only what lies between two fixes at driving speed: time and distance after the last one are held back and
/// added when the car drives on. So waiting in the driveway before setting off, the crawl into a parking space and the walk
/// away from the car are never part of it. It ends after `endAfter_s` without driving speed, after a gap with no fixes of
/// `gap_s`, or when the app says so (`finish`: the arrival, or recording turned off).
///
/// Codable, so the drive in progress can be saved now and then and survive the app being killed.
public struct DriveRecorder: Codable, Equatable {
    public struct Config: Codable, Equatable {
        public var drive_mps = 3.5            // faster than a walk or a run
        public var slow_mps = 4.5             // about 10 mph
        public var stop_s = 180.0             // standing this long is a stop, not traffic
        public var endAfter_s = 600.0         // no driving for this long ends the drive
        public var gap_s = 600.0              // no fixes for this long ends it too
        public var minDistance_m = 500.0, minDuration_s = 60.0
        public var worstAccuracy_m = 50.0, maxSpeed_mps = 70.0, minHop_m = 8.0
        public var linePoint_m = 25.0
        public init() {}
    }

    /// Totals since the last fix at driving speed, not yet part of the drive.
    private struct Tail: Codable, Equatable {
        var distance_m = 0.0, slow_s = 0.0, over_s = 0.0, limitKnown_s = 0.0
        var stops: [DriveStop] = []
        var points: [DriveLine.Point] = []
    }

    private struct Open: Codable, Equatable {
        var record: DriveRecord
        var points: [DriveLine.Point]
        var tail = Tail()
        var lastDriving: Double
        var last: DriveLine.Point          // the last fix
        var lastTime: Double
        var anchor: DriveLine.Point        // the last place a hop was counted from
        var lastSpeed: Double?
        var standingSince: Double?
    }

    public var config = Config()
    private var open: Open?

    public init(config: Config = Config()) { self.config = config }

    public var isRecording: Bool { open != nil }
    /// When the drive in progress was last at driving speed; nil when there is none.
    public var lastDriving: Double? { open?.lastDriving }

    /// `canStart`: a route is being followed or free drive is on. A drive already going takes every fix.
    /// Returns a drive that this fix showed to be over.
    public mutating func add(_ s: DriveSample, canStart: Bool) -> DriveRecord? {
        guard s.accuracy_m >= 0, s.accuracy_m <= config.worstAccuracy_m else { return nil }
        let p = DriveLine.Point(s.lat, s.lon)
        let speed = s.speed_mps.flatMap { $0 >= 0 && $0 <= config.maxSpeed_mps ? $0 : nil }
        var ended: DriveRecord?
        if let o = open, s.time - o.lastTime >= config.gap_s || s.time - o.lastDriving >= config.endAfter_s || s.time < o.lastTime {
            ended = finish()
        }
        guard var o = open else {
            if canStart, let speed, speed >= config.drive_mps {
                let from = DriveEnd(lat: s.lat, lon: s.lon)
                var r = DriveRecord(id: "\(Int(s.time))", start: s.time, end: s.time, from: from, to: from)
                r.top_mps = 0
                open = Open(record: r, points: [p], lastDriving: s.time, last: p, lastTime: s.time, anchor: p, lastSpeed: speed)
            }
            return ended
        }
        let dt = s.time - o.lastTime
        let hop = o.anchor.meters(to: p)
        // Jitter of a standing car is under `minHop_m` and at no speed; the anchor stays so creeping still adds up.
        if hop >= config.minHop_m && (speed ?? 1) >= 0.5 {
            if dt > 0, hop / max(s.time - o.lastTime, 1) <= config.maxSpeed_mps { o.tail.distance_m += hop }
            o.anchor = p
        }
        let v = speed ?? (dt > 0 ? min(o.last.meters(to: p) / dt, config.maxSpeed_mps) : 0)
        if v < 1 {
            o.standingSince = o.standingSince ?? o.lastTime
        } else if let since = o.standingSince {
            if s.time - since >= config.stop_s {
                let at = o.anchor
                o.tail.stops.append(DriveStop(lat: at.lat, lon: at.lon, at: since, duration_s: s.time - since))
                o.tail.slow_s = max(o.tail.slow_s - (o.lastTime - since), 0)  // it was counted as traffic while it lasted
            }
            o.standingSince = nil
        }
        if dt > 0, dt <= 30 {
            if v < config.slow_mps { o.tail.slow_s += dt }
            if let limit = s.limit_mps, limit > 0, v >= config.drive_mps {
                o.tail.limitKnown_s += dt
                if v > limit { o.tail.over_s += dt }
            }
        }
        // One wild GPS speed must not become the top speed: two fixes in a row have to reach it.
        if let speed, let before = o.lastSpeed, s.accuracy_m <= 30 { o.record.top_mps = max(o.record.top_mps, min(speed, before)) }
        if (o.tail.points.last ?? o.points.last).map({ $0.meters(to: p) >= config.linePoint_m }) ?? true { o.tail.points.append(p) }
        if v >= config.drive_mps {
            o.record.distance_m += o.tail.distance_m
            o.record.slow_s += o.tail.slow_s
            o.record.over_s += o.tail.over_s
            o.record.limitKnown_s += o.tail.limitKnown_s
            o.record.stops += o.tail.stops
            o.record.stopped_s += o.tail.stops.reduce(0) { $0 + $1.duration_s }
            o.points += o.tail.points
            o.tail = Tail()
            o.record.end = s.time
            o.record.to = DriveEnd(lat: s.lat, lon: s.lon)
            o.lastDriving = s.time
        }
        o.last = p; o.lastTime = s.time; o.lastSpeed = speed
        open = o
        return ended
    }

    /// Ends the drive now. nil when there is none, or it was too short to be one.
    public mutating func finish() -> DriveRecord? {
        guard let o = open else { return nil }
        open = nil
        var r = o.record
        guard r.distance_m >= config.minDistance_m, r.duration_s >= config.minDuration_s else { return nil }
        var points = o.points
        let last = DriveLine.Point(r.to.lat, r.to.lon)
        if points.last != last { points.append(last) }
        r.line = DriveLine.encode(DriveLine.simplify(points, tolerance_m: 12))
        return r
    }

    /// Throws the drive in progress away (recording turned off, history deleted).
    public mutating func discard() { open = nil }
}
