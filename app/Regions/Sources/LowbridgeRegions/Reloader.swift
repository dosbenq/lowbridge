import Foundation

/// Something that keeps a region's files open: the route engine (mmap'd graph), the map (PMTiles) or the search
/// index. `close` must not return until every handle and mapping on the files is released and nothing can start
/// using them again; `reopen` opens whatever the active region is now (or shows a "no map" state when none is).
@MainActor
public protocol RegionDataConsumer: AnyObject {
    var consumerName: String { get }
    func close() async
    func reopen() async
}

/// Runs a change to the installed regions (install, update, delete) without anyone holding the old files:
/// stop the users, swap, reopen them (#133). Changes run one at a time, in the order they were asked for.
/// Reopen runs even when the swap throws, so a failed install leaves the app working on what it had.
@MainActor
public final class RegionReloader {
    public let consumers: [RegionDataConsumer]
    public private(set) var changing = false
    /// Called with each step ("close engine", "swap", "reopen engine") for the log.
    public var onStep: (String) -> Void = { _ in }
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Consumers close in the order given and reopen in reverse, so list the slowest to reopen (the engine) first
    /// and the one the user sees first (the map) last.
    public init(_ consumers: [RegionDataConsumer]) { self.consumers = consumers }

    public func change<T>(_ swap: @MainActor () async throws -> T) async throws -> T {
        if changing { await withCheckedContinuation { waiting.append($0) } }  // the slot is handed over, `changing` stays true
        changing = true
        defer {
            if waiting.isEmpty { changing = false } else { waiting.removeFirst().resume() }
        }
        for c in consumers { onStep("close \(c.consumerName)"); await c.close() }
        let result: Result<T, Error>
        onStep("swap")
        do { result = .success(try await swap()) } catch { result = .failure(error) }
        for c in consumers.reversed() { onStep("reopen \(c.consumerName)"); await c.reopen() }
        onStep("done")
        return try result.get()
    }
}
