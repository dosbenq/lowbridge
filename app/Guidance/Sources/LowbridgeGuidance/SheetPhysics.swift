/// The one bottom sheet (interface-next): its three heights and how a finger moves between them. Heights are the visible
/// height in points, and "up" is positive. The view only draws what this answers, so it is tested here.
public enum SheetDetent: Int, Sendable, CaseIterable { case low, mid, full }

public struct SheetStops: Equatable, Sendable {
    public private(set) var low: Double, mid: Double, full: Double

    /// `low` is what always shows, `mid` what the screen wants half open (nil: no half stop), `full` all the room there is.
    /// Stops closer than `closest` are one: two heights a few points apart read as a sheet that did not move.
    public init(low: Double, mid: Double?, full: Double, closest: Double = 64) {
        let room = max(full, 0)
        let bottom = min(max(low, 0), room)
        var middle = min(room, max(bottom, mid ?? bottom))
        if middle - bottom < closest { middle = bottom }
        var top = room
        if top - middle < closest { top = middle }
        self.low = bottom
        self.mid = middle
        self.full = top
    }

    public subscript(_ detent: SheetDetent) -> Double {
        switch detent { case .low: low; case .mid: mid; case .full: full }
    }
}

public enum SheetPhysics {
    /// How far below the low stop a finger can pull, and how much of its travel counts there.
    static let give = 24.0, resistance = 0.25
    /// How far ahead a flick carries the sheet, in seconds of its speed.
    static let throwTime = 0.18

    /// Where a finger moving `up` points takes the sheet. `listAtTop` is false while the list under it is scrolled down:
    /// a downward drag belongs to the list then. `holdsList` says the sheet used the movement, so the list must not scroll.
    public static func move(_ height: Double, up: Double, listAtTop: Bool, stops: SheetStops) -> (height: Double, holdsList: Bool) {
        if up > 0 {
            guard height < stops.full else { return (height, false) }
            return (min(stops.full, height + up), true)
        }
        guard up < 0, listAtTop else { return (height, false) }
        var next = height + up
        if next < stops.low { next = max(stops.low - give, min(height, stops.low) + min(0, next - min(height, stops.low)) * resistance) }
        return (next, true)
    }

    /// The stop a released sheet goes to: the one nearest to where its speed was carrying it.
    public static func settle(_ height: Double, velocity: Double, stops: SheetStops) -> SheetDetent {
        let projected = height + velocity * throwTime
        return SheetDetent.allCases.min { abs(stops[$0] - projected) < abs(stops[$1] - projected) } ?? .mid
    }

    /// A tap on the handle: one stop higher, and from the top back to half open.
    public static func next(after detent: SheetDetent, stops: SheetStops) -> SheetDetent {
        if detent == .full { return .mid }
        if stops[detent] < stops.mid { return .mid }
        if stops.mid < stops.full { return .full }
        return .low
    }
}
