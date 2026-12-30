import Foundation

/// Remove and Retry on the drive bar (interface-next): each belongs to one stop, in one of two fixed places. A button never
/// moves while it can be pressed, so none ever has to ignore a finger.
public struct StopActions: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case remove, retry }

    public struct Action: Equatable, Sendable {
        public var kind: Kind
        public var stop: UUID
        public var name: String
        public var until: Date
    }

    public static let lasts_s = 15.0
    /// Left and right. An empty place stays empty, so the other button does not shift.
    public private(set) var places: [Action?] = [nil, nil]

    public init() {}

    public var isEmpty: Bool { places.allSatisfy { $0 == nil } }
    public var nextExpiry: Date? { places.compactMap { $0?.until }.min() }

    /// The same stop keeps its place; else a free one; else the one that has been there longest.
    public mutating func add(_ kind: Kind, stop: UUID, name: String, now: Date) {
        let i = places.firstIndex { $0?.stop == stop }
            ?? places.firstIndex { $0 == nil }
            ?? places.indices.min { places[$0]!.until < places[$1]!.until }!
        places[i] = Action(kind: kind, stop: stop, name: name, until: now.addingTimeInterval(Self.lasts_s))
    }

    /// Takes away what has run out, and what `gone` says no longer makes sense (a stop reached or removed).
    public mutating func expire(now: Date, gone: (Action) -> Bool = { _ in false }) {
        for i in places.indices { if let a = places[i], a.until <= now || gone(a) { places[i] = nil } }
    }

    /// The press: the action leaves its place.
    public mutating func take(_ stop: UUID) -> Action? {
        guard let i = places.firstIndex(where: { $0?.stop == stop }) else { return nil }
        defer { places[i] = nil }
        return places[i]
    }
}
