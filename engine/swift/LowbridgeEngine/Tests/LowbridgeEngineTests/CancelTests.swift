import Foundation
import XCTest
@testable import LowbridgeEngine

/// #155 cancellation and #148 concurrent requests, on the committed Durham graph (35k edges: a search runs past one poll interval).
final class CancelTests: XCTestCase {
    static let graph = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../tests/regression/durham.graph").standardized.path
    static let engine = try! Engine(graphPath: graph)

    func request(_ n: Int? = nil, tolls: Bool = false, to: (Double, Double) = (36.05, -78.9)) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.95, lon: -78.94), destination: Coordinate(lat: to.0, lon: to.1))
        r.departure_time = "2026-12-16T15:00:00Z"  // fixed, so conditional restrictions do not move between runs
        if n != nil || tolls { r.options = RouteOptions(avoid_tolls: tolls ? true : nil, alternatives: n) }
        return r
    }

    /// The response as bytes without the wall time.
    func bytes(_ r: RouteResponse) -> Data {
        var r = r; r.meta.compute_ms = 0
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try! enc.encode(r)
    }

    func testPreCancelledReturnsAtOnce() {
        let t = CancelToken(); t.cancel()
        let t0 = DispatchTime.now().uptimeNanoseconds
        let r = Self.engine.route(request(3), cancel: t)
        XCTAssertEqual(r.status, "error")
        XCTAssertEqual(r.error?.code, "cancelled")
        XCTAssertNil(r.route); XCTAssertNil(r.routes)
        XCTAssertLessThan(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6, 5)
    }

    /// A token that is never cancelled changes nothing; a cancelled request, whenever it is cancelled (before the first search, inside
    /// one, between alternative searches, while the alternatives are built), answers `cancelled` and leaves the engine as it was.
    func testCancelAtEveryStageThenSameAnswer() {
        let e = Self.engine, req = request(3)
        let want = bytes(e.route(req))
        let free = CancelToken()
        XCTAssertEqual(bytes(e.route(req, cancel: free)), want)  // never cancelled: identical, and the loop did poll
        let polls = free.polls
        XCTAssertGreaterThan(polls, 5)
        XCTAssertEqual(bytes(e.route(request(), cancel: CancelToken())), bytes(e.route(request())))
        for k in Set([1, 2, 3, 4, polls / 4, polls / 2, 3 * polls / 4, polls - 1, polls]) {
            let t = CancelToken(cancelAtPoll: k)
            let r = e.route(req, cancel: t)
            XCTAssertEqual(r.error?.code, "cancelled", "cancelled at poll \(k) of \(polls)")
            XCTAssertNil(r.route); XCTAssertNil(r.routes)
            XCTAssertLessThanOrEqual(t.polls, k + 1, "stops at the poll that saw the cancel")
            XCTAssertEqual(bytes(e.route(req)), want, "search state clean after a cancel at poll \(k)")  // labels, heaps, closed edges reset
        }
        XCTAssertEqual(bytes(e.route(req, cancel: CancelToken(cancelAtPoll: polls + 1))), want)  // cancelled after the last poll: complete answer
    }

    /// A cancelled search ends within one poll interval of the cancel, a small part of the full search.
    func testCancelInsideSearchIsPrompt() {
        let e = Self.engine
        let full = CancelToken()
        _ = e.route(request(), cancel: full)
        XCTAssertGreaterThan(full.polls, 3, "this trip must settle more than 2 poll intervals")
        let t = CancelToken(cancelAtPoll: 3)  // poll 1: request start, 2: search start, 3: after the first interval
        let r = e.route(request(), cancel: t)
        XCTAssertEqual(r.error?.code, "cancelled")
        XCTAssertEqual(t.polls, 4)  // plus the one that tells "stopped early" from "no route"; no second interval was searched
    }

    /// #148: requests from several threads (with and without alternatives, avoid options, one cancelled) get the answers they get alone.
    func testConcurrentRequestsMatchSerial() {
        let e = Self.engine
        let reqs = [request(), request(3), request(3, tolls: true), request(nil, tolls: true, to: (36.04, -78.899)), request(2, to: (36.01, -78.976))]
        let want = reqs.map { bytes(e.route($0)) }
        XCTAssertNotNil(e.route(reqs[1]).routes)
        let lock = NSLock()
        var bad: [String] = []
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            let k = i % reqs.count
            if i % 8 == 7 {
                let t = CancelToken(); t.cancel()
                let c = e.route(reqs[k], cancel: t).error?.code
                if c != "cancelled" { lock.withLock { bad.append("request \(i) not cancelled: \(c ?? "ok")") } }
            } else if bytes(e.route(reqs[k])) != want[k] {
                lock.withLock { bad.append("request \(i) (trip \(k)) differs from its serial answer") }
            }
        }
        XCTAssertEqual(bad, [])
    }
}
