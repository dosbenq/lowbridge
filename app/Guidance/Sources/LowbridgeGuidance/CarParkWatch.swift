import Foundation

/// Remembering the parking spot by itself: the car's audio goes away near the destination while the car is standing. Pure values,
/// no AVFoundation or CoreLocation, so `swift test` covers the rules; the app's `ArrivalSession` feeds it and applies the events.

/// One place the phone's sound can play, as far as these rules care.
public struct AudioOutput: Equatable, Sendable {
    public enum Kind: Sendable { case carPlay, bluetooth, usb, other }
    public var kind: Kind
    public var name: String
    public init(kind: Kind, name: String) { self.kind = kind; self.name = name }

    /// Names that say it is worn, not built into a car. Whatever else is Bluetooth or USB still has to be driven with.
    static let wornNames = ["airpods", "buds", "headphone", "headset", "earphone", "beats"]

    public var mayBeCar: Bool {
        switch kind {
        case .carPlay: true
        case .bluetooth, .usb: !Self.wornNames.contains { name.lowercased().contains($0) }
        case .other: false
        }
    }
}

public struct CarParkWatch: Sendable {
    public enum Event: Equatable, Sendable {
        case parked(GeoPoint)   // save this as where the car is
        case droveOff           // the last `parked` was wrong: the car went on
    }

    public static let drivingSpeed_mps = 6.0
    /// An output is the car's once it has been connected for this long at driving speed. Headphones put on after parking never are.
    public static let drivingNeeded_s = 45.0
    /// Faster than this when the sound goes, and the car is not being left.
    public static let slowSpeed_mps = 3.0
    public static let goodAccuracy_m = 50.0
    /// The newest good fix with the car connected must be this recent: GPS is often gone inside a garage.
    public static let spotAge_s = 300.0
    /// "Near the destination": the same reach as the parking list.
    public static let near_m = ParkingRanker.walkRange_m
    /// Drivers often tap Done before they switch off, so a drive that has ended is still watched this long.
    public static let afterDrive_s = 600.0
    /// This long at driving speed after a save takes it back, if the car's audio is back or the save is only `glitch_s` old.
    public static let driveOff_s = 10.0, glitch_s = 120.0
    /// Fixes farther apart than this say nothing about the time between them.
    static let maxGap_s = 5.0

    /// Names of the outputs that proved to be a car. Kept in memory only, so a short second drive needs no new proof.
    private var cars: Set<String> = []
    private var driven_s: [String: Double] = [:]
    private var connected: Set<String> = []
    private var active = false
    private var endedAt: Date?
    private var destination: GeoPoint?
    private var arrived = false
    private var speed_mps = 0.0
    private var fixedAt: Date?
    private var spot: (point: GeoPoint, at: Date)?
    private var savedAt: Date?
    private var movingSince: Date?
    private var standingDown = false

    public init() {}

    /// A drive started.
    public mutating func begin() {
        active = true; endedAt = nil; destination = nil; arrived = false; connected = []; spot = nil; savedAt = nil; movingSince = nil; fixedAt = nil
        standingDown = false; speed_mps = 0
    }

    /// The drive ended (Done, End, or the walk took over).
    public mutating func end(at: Date) {
        guard active else { return }
        active = false; endedAt = at
    }

    /// The driver saved or forgot the spot by hand: theirs stands for the rest of this drive.
    public mutating func standDown() { standingDown = true; savedAt = nil; movingSince = nil }

    /// Every real GPS fix (not an estimated one). `destination` is nil once the drive is over; `outputs` empty means iOS did not say.
    public mutating func fix(_ point: GeoPoint, speed_mps speed: Double, accuracy_m: Double, outputs: [AudioOutput], destination d: GeoPoint?, arrived isThere: Bool, at: Date) -> Event? {
        let gap = fixedAt.map { at.timeIntervalSince($0) } ?? .infinity
        fixedAt = at
        if speed >= 0 { speed_mps = speed }
        if active, let d { destination = d; arrived = isThere }

        var lost = false
        if !outputs.isEmpty {
            let now = Set(outputs.filter(\.mayBeCar).map(\.name))
            if speed >= Self.drivingSpeed_mps, gap > 0, gap <= Self.maxGap_s {
                for name in now.intersection(connected) {
                    driven_s[name, default: 0] += gap
                    if driven_s[name, default: 0] >= Self.drivingNeeded_s { cars.insert(name) }
                }
            }
            lost = !connected.intersection(cars).isEmpty && now.isDisjoint(with: cars)
            connected = now
        }
        let inCar = !connected.isDisjoint(with: cars)
        if inCar, accuracy_m >= 0, accuracy_m <= Self.goodAccuracy_m { spot = (point, at) }
        if lost, let e = left(at: at) { return e }
        return drivingOn(speed: speed, inCar: inCar, at: at)
    }

    /// iOS said these outputs went away. It can come when no fix does (a garage).
    public mutating func removed(_ outputs: [AudioOutput], at: Date) -> Event? {
        let gone = Set(outputs.filter(\.mayBeCar).map(\.name))
        connected.subtract(gone)
        guard !gone.isDisjoint(with: cars), connected.isDisjoint(with: cars) else { return nil }
        return left(at: at)
    }

    private mutating func left(at: Date) -> Event? {
        let watching = active || endedAt.map { at.timeIntervalSince($0) <= Self.afterDrive_s } == true
        guard watching, !standingDown, savedAt == nil, speed_mps < Self.slowSpeed_mps,
              let s = spot, at.timeIntervalSince(s.at) <= Self.spotAge_s, let d = destination,
              arrived || RouteTracker.meters(s.point, d) <= Self.near_m else { return nil }
        savedAt = at; movingSince = nil
        return .parked(s.point)
    }

    private mutating func drivingOn(speed: Double, inCar: Bool, at: Date) -> Event? {
        guard let saved = savedAt, speed >= Self.drivingSpeed_mps else { movingSince = nil; return nil }
        let since = movingSince ?? at
        movingSince = since
        // Without the car's audio, only a drive that goes on straight away counts: later it may be a bus or a train from the car park.
        guard at.timeIntervalSince(since) >= Self.driveOff_s, inCar || since.timeIntervalSince(saved) <= Self.glitch_s else { return nil }
        savedAt = nil; movingSince = nil
        return .droveOff
    }
}
