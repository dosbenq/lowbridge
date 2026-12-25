import Foundation

/// The one traffic light the map animates: the next signal ahead, as the car comes up to it, waits at it and pulls away.
/// Built from distance and speed only. OSM has no signal timing, so nothing here knows, implies or draws a colour.
public struct LightFocus: Equatable {
    public enum Phase: Equatable {
        case approach  // coming up to it: rings spread on the road
        case waiting   // stopped at it: one slow breath
        case leaving   // pulled away after waiting: the rings let go
    }
    public var key: String  // `RoadWarning.placeKey`: the same light across reroutes and free-drive fixes
    public var location: GeoPoint
    public var phase: Phase

    /// The signs to draw as small icons while the light `key` is on the mast: not that light, and not a signal less than
    /// `LightFocusTracker.approach_m` past it, whose icon would sit behind the mast's head and read as a second lamp on it.
    /// That one takes the mast as soon as this one is passed. `ws`: nearest first.
    public static func smallSigns(_ ws: [RoadWarning], focused key: String?) -> [RoadWarning] {
        guard let f = ws.first(where: { $0.placeKey == key }) else { return ws }
        return ws.filter { w in
            w.placeKey != key && !(w.kind == .signals && w.at_m > f.at_m && w.at_m - f.at_m < LightFocusTracker.approach_m)
        }
    }
}

public struct LightFocusTracker {
    /// Focus starts this far out (about 500 ft); once on a light it holds to `release_m`, so GPS jitter cannot flicker it.
    public static let approach_m = 150.0, release_m = 170.0
    /// Stopped this close counts as waiting at the light: room for a few cars in front.
    public static let wait_m = 60.0
    /// Kept until this far past the mapped node, the same as `MapSigns.visible`.
    public static let passed_m = -10.0
    /// Two speeds, so creeping in a queue does not switch back and forth.
    public static let stopped_mps = 1.0, moving_mps = 2.5

    private var current: LightFocus?
    public init() {}

    /// Once per fix. `ws`: the signs the map draws, nearest first; `traveled_m`: route distance driven (0 in free drive,
    /// where `at_m` is measured from the car). `speed_mps` nil (the fix has no speed): the phase stays as it was.
    public mutating func update(_ ws: [RoadWarning], traveled_m t: Double, speed_mps v: Double?) -> LightFocus? {
        guard let w = ws.first(where: { $0.kind == .signals && $0.at_m - t >= Self.passed_m }),
              w.at_m - t <= (current?.key == w.placeKey ? Self.release_m : Self.approach_m) else {
            current = nil
            return nil
        }
        var phase = current?.key == w.placeKey ? current!.phase : .approach
        if let v {
            if phase == .waiting {
                if v > Self.moving_mps { phase = .leaving }
            } else if v < Self.stopped_mps && w.at_m - t <= Self.wait_m {
                phase = .waiting
            }
        }
        current = LightFocus(key: w.placeKey, location: w.location, phase: phase)
        return current
    }
}

/// What the focused light looks like at one instant: plain numbers (points and 0...1) for the map layers to take.
public struct LightPulse: Equatable {
    /// A circle lying on the road, centred on the light. `fill` and `stroke` are opacities.
    public struct Ring: Equatable {
        public var radius = 0.0, fill = 0.0, stroke = 0.0, width = 0.0
        public func faded(_ f: Double) -> Ring { Ring(radius: radius, fill: fill * f, stroke: stroke * f, width: width) }
    }
    /// The mast: opacity, and how far below its resting place it still is (points; negative during the overshoot).
    public var opacity = 0.0, drop = 0.0
    public var disc = Ring(), ripple1 = Ring(), ripple2 = Ring()

    public static let rise_s = 0.45, fade_s = 0.6, ripple_s = 1.6, breath_s = 3.2
    static let drop_pt = 22.0

    /// `shown_s`: since this light took the focus; `phase_s`: since its phase began. `still`: Reduce Motion, one static ring.
    public static func at(_ phase: LightFocus.Phase, shown_s: Double, phase_s: Double, still: Bool) -> LightPulse {
        var p = LightPulse()
        if still {
            p.opacity = 1
            if phase != .leaving { p.disc = Ring(radius: 48, fill: 0.12, stroke: 0.6, width: 3) }
            return p
        }
        let appear = clamp(shown_s / rise_s)
        p.opacity = clamp(appear * 3)
        p.drop = drop_pt * (1 - overshoot(appear))
        switch phase {
        case .approach:
            p.ripple1 = ripple(phase_s, delay: 0, appear: appear)
            p.ripple2 = ripple(phase_s, delay: ripple_s / 2, appear: appear)
            p.disc = Ring(radius: 16 * appear, fill: 0.14 * appear, stroke: 0, width: 0)
        case .waiting:
            let b = (1 - cos(phase_s * 2 * .pi / breath_s)) / 2, inn = clamp(phase_s / fade_s)
            p.disc = Ring(radius: 56 + 16 * b, fill: (0.10 + 0.07 * b) * inn, stroke: (0.75 - 0.2 * b) * inn, width: 3.5)
            p.ripple1 = Ring(radius: 90 + 10 * b, fill: 0, stroke: (0.18 + 0.1 * b) * inn, width: 1.5)
        case .leaving:
            let left = 1 - clamp(phase_s / fade_s)
            p.disc = Ring(radius: 56 + 30 * (1 - left), fill: 0.1 * left, stroke: 0.45 * left, width: 3)
        }
        return p
    }

    /// The last frame, `gone_s` after the light lost the focus (passed it, lane stage, end of the drive).
    public func faded(gone_s: Double) -> LightPulse {
        let f = 1 - Self.clamp(gone_s / Self.fade_s)
        var p = self
        p.opacity *= f; p.disc = disc.faded(f); p.ripple1 = ripple1.faded(f); p.ripple2 = ripple2.faded(f)
        return p
    }

    /// A ring that spreads from the light and thins out, once every `ripple_s`; the second one starts half a turn later.
    private static func ripple(_ t: Double, delay: Double, appear: Double) -> Ring {
        guard t >= delay else { return Ring() }
        let q = (t - delay).truncatingRemainder(dividingBy: ripple_s) / ripple_s, e = 1 - pow(1 - q, 2.2)
        return Ring(radius: 14 + 84 * e, fill: 0.09 * (1 - q) * appear, stroke: 0.95 * (1 - q * q) * appear, width: 4.2 - 2.2 * q)
    }

    private static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    /// Rises a little past its place and settles.
    private static func overshoot(_ x: Double) -> Double { 1 + 3.2 * pow(x - 1, 3) + 2.2 * pow(x - 1, 2) }
}
