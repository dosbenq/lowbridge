import Foundation

/// Follow or free camera during guidance (LB-097). Pure logic; the map view reports what the driver's fingers do and
/// asks `follows` before it moves the camera on a fix.
///
/// - Any pan, pinch, rotate or tilt switches to `.free`: fixes no longer move the camera, so the driver can look around.
/// - `recenter()` (the Recenter button) goes back to `.follow`.
/// - After `autoRecenterAfter` seconds with no touch, while the car is moving, `tick` asks for a recenter, but never
///   while a finger is down or a gesture is still running.
/// - Guidance and voice do not depend on this: only the camera does.
public struct CameraFollow: Equatable {
    public enum Mode: Equatable { case follow, free }

    public static let autoRecenterAfter: Double = 15
    /// Below this the car is standing (traffic light, parking): free mode stays put.
    public static let movingSpeed_mps: Double = 1.5

    public private(set) var mode: Mode = .follow
    public private(set) var gestureActive = false
    public private(set) var lastTouch: Double?

    public init() {}

    /// True: a fix moves the camera (and the lane stage camera, LB-068, which is part of the follow camera).
    public var follows: Bool { mode == .follow }

    /// The first touch of a user gesture, or a gesture that began (map region change with a gesture reason).
    public mutating func gestureBegan(at now: Double) {
        mode = .free
        gestureActive = true
        lastTouch = now
    }

    /// Fingers lifted and any inertia finished.
    public mutating func gestureEnded(at now: Double) {
        gestureActive = false
        lastTouch = now
    }

    /// Still touching: pushes the 15 s window out.
    public mutating func touched(at now: Double) { lastTouch = now }

    /// The Recenter button. Returns true when the mode changed (the camera should ease back).
    @discardableResult
    public mutating func recenter() -> Bool {
        let was = mode
        mode = .follow
        gestureActive = false
        lastTouch = nil
        return was != .follow
    }

    /// Called on every fix. True: auto-recenter now (the mode is already `.follow` again).
    public mutating func tick(now: Double, speed_mps: Double) -> Bool {
        guard mode == .free, !gestureActive, speed_mps >= Self.movingSpeed_mps,
              let t = lastTouch, now - t >= Self.autoRecenterAfter else { return false }
        return recenter()
    }

    /// A new trip, or guidance ended.
    public mutating func reset() { self = CameraFollow() }
}
