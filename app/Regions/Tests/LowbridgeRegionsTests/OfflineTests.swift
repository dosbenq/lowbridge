import XCTest
@testable import LowbridgeRegions

final class OfflineTests: XCTestCase {
    func tmp() -> URL { FileManager.default.temporaryDirectory.appending(path: "off-" + UUID().uuidString) }
    func blob(_ n: Int, _ b: UInt8 = 7) -> Data { Data(repeating: b, count: n) }

    // MARK: cap, LRU, pinned

    func testCapEvictsLeastRecentlyUsedFirst() {
        let c = TileDiskCache(directory: tmp(), limitBytes: 1000)
        for i in 0..<9 { c.put("v/\(i)", blob(100)) }
        XCTAssertNotNil(c.get("v/0"))
        c.put("v/9", blob(100)); c.put("v/10", blob(100))
        XCTAssertLessThanOrEqual(c.totalBytes, 1000)
        XCTAssertNotNil(c.get("v/0"), "recently used survives")
        XCTAssertNil(c.get("v/1"), "least recently used goes first")
        XCTAssertNotNil(c.get("v/10"))
    }

    func testLoweringTheCapEvictsAtOnce() {
        let c = TileDiskCache(directory: tmp(), limitBytes: 10_000)
        for i in 0..<50 { c.put("v/\(i)", blob(100)) }
        c.limitBytes = 1000
        XCTAssertLessThanOrEqual(c.totalBytes, 1000)
    }

    func testPinnedKeysAreOutsideTheCapAndSurviveEvictionAndClear() {
        let pin = tmp()
        let c = TileDiskCache(directory: tmp(), limitBytes: 500, pinnedDirectory: pin)
        XCTAssertTrue(c.pin("t/1/2/3", blob(400)))
        for i in 0..<20 { c.put("v/\(i)", blob(100)) }
        XCTAssertLessThanOrEqual(c.totalBytes, 500)
        XCTAssertEqual(c.pinnedBytes, 400)
        XCTAssertEqual(c.get("t/1/2/3"), blob(400))
        c.clear(); c.remove(version: "v"); c.remove(versionsExcept: ["x"])
        XCTAssertEqual(c.get("t/1/2/3"), blob(400))
        XCTAssertEqual(TileDiskCache(directory: tmp(), pinnedDirectory: pin).pinnedKeys, ["t/1/2/3"])
        c.unpin(["t/1/2/3"])
        XCTAssertNil(c.get("t/1/2/3"))
        XCTAssertEqual(c.pinnedBytes, 0)
    }

    func testPinFromCacheCopiesWhatRoutingFetched() {
        let c = TileDiskCache(directory: tmp(), limitBytes: 10_000, pinnedDirectory: tmp())
        c.put("v/local/10/1/2", blob(50, 9))
        XCTAssertTrue(c.pinFromCache("v/local/10/1/2"))
        XCTAssertFalse(c.pinFromCache("v/nothing"))
        c.clear()
        XCTAssertEqual(c.get("v/local/10/1/2"), blob(50, 9))
    }

    func testRecordingNotesEveryKeyTouched() {
        let c = TileDiskCache(directory: tmp(), pinnedDirectory: tmp())
        c.put("a", blob(1)); c.startRecording()
        _ = c.get("a"); _ = c.get("missing"); c.put("b", blob(1))
        XCTAssertEqual(c.stopRecording(), ["a", "missing", "b"])
        _ = c.get("a")
        XCTAssertEqual(c.stopRecording(), [])
    }

    // MARK: policy and budget

    func testCellularGuardKeepsTheFirstTwentyKilometres() {
        let p = DownloadPolicy(wifiOnlyFar: true)
        XCTAssertTrue(p.allows(km: 19.9, onExpensive: true))
        XCTAssertTrue(p.allows(km: 20, onExpensive: true))
        XCTAssertFalse(p.allows(km: 20.1, onExpensive: true))
        XCTAssertTrue(p.allows(km: 200, onExpensive: false))
        XCTAssertTrue(DownloadPolicy(wifiOnlyFar: false).allows(km: 200, onExpensive: true))
    }

    final class Clock: @unchecked Sendable { var t = 0.0 }
    func testByteBudgetWaitsForTheWindow() async {
        let clock = Clock()
        let b = ByteBudget(bytesPerMinute: 100, now: { clock.t }, sleep: { clock.t += $0 })
        await b.reserve(60); XCTAssertEqual(clock.t, 0)
        await b.reserve(30); XCTAssertEqual(clock.t, 0)
        await b.reserve(30)
        XCTAssertEqual(clock.t, 60, accuracy: 0.2)
        await b.reserve(500)
        XCTAssertLessThanOrEqual(clock.t, 125)
    }

    // MARK: downloader

    final class Disk: @unchecked Sendable {
        let lock = NSLock(); var have = Set<String>(); var running = 0, peak = 0; var failOn: String?
        func job(_ id: String, km: Double, bytes: Int = 10) -> DownloadJob {
            DownloadJob(id: id, bytes: bytes, km: km, have: { self.lock.withLock { self.have.contains(id) } }, run: {
                self.lock.withLock { self.running += 1; self.peak = max(self.peak, self.running) }
                try? await Task.sleep(for: .milliseconds(5))
                self.lock.withLock { self.running -= 1 }
                if self.failOn == id { throw URLError(.notConnectedToInternet) }
                self.lock.withLock { _ = self.have.insert(id) }
                return bytes
            })
        }
    }

    func testDeferredOnCellularThenResumedOnWiFiFetchesOnlyTheRest() async {
        let d = Disk(), jobs = (0..<10).map { d.job("j\($0)", km: Double($0) * 10) }
        let pol = DownloadPolicy(wifiOnlyFar: true, maxBytesPerMinute: 0)
        let r1 = await OfflineDownloader.run(jobs, policy: pol, onExpensive: { true })
        XCTAssertEqual(r1.done, 3)
        XCTAssertEqual(r1.deferred, 7); XCTAssertEqual(r1.deferredBytes, 70); XCTAssertFalse(r1.complete)
        let r2 = await OfflineDownloader.run(jobs, policy: pol, onExpensive: { false })
        XCTAssertEqual(r2.skipped, 3); XCTAssertEqual(r2.done, 7); XCTAssertTrue(r2.complete)
    }

    func testParallelLimit() async {
        let d = Disk(), jobs = (0..<20).map { d.job("j\($0)", km: 0) }
        _ = await OfflineDownloader.run(jobs, policy: DownloadPolicy(maxParallel: 3, maxBytesPerMinute: 0), onExpensive: { false })
        XCTAssertLessThanOrEqual(d.peak, 3); XCTAssertGreaterThan(d.peak, 1)
    }

    func testNoConnectionStopsTheRun() async {
        let d = Disk(); d.failOn = "j2"
        let jobs = (0..<30).map { d.job("j\($0)", km: 0) }
        let r = await OfflineDownloader.run(jobs, policy: DownloadPolicy(maxParallel: 1, maxBytesPerMinute: 0), onExpensive: { false })
        XCTAssertEqual(r.done, 2); XCTAssertEqual(r.failed, 28); XCTAssertNotNil(r.firstError)
        XCTAssertEqual(d.have.count, 2)
    }

    // MARK: store

    func testDeletingOneAreaKeepsKeysAnotherHolds() {
        let s = SavedAreaStore(file: tmp().appending(path: "areas.json"))
        s.upsert(SavedArea(id: "a", name: "A", kind: .area, bbox: [0, 0, 1, 1], tileKeys: ["t/1/0/0", "t/1/0/1"], cellKeys: ["c1", "c2"]))
        s.upsert(SavedArea(id: "b", name: "B", kind: .trip, bbox: [0, 0, 1, 1], tileKeys: ["t/1/0/1"], cellKeys: ["c2", "c3"]))
        let gone = s.remove("a")
        XCTAssertEqual(gone.tiles, ["t/1/0/0"]); XCTAssertEqual(gone.cells, ["c1"])
        XCTAssertEqual(s.all.map(\.id), ["b"])
    }

    func testStoreSurvivesRelaunch() {
        let f = tmp().appending(path: "areas.json")
        SavedAreaStore(file: f).upsert(SavedArea(id: "a", name: "Durham", kind: .area, bbox: [1, 2, 3, 4], state: .complete, savedBytes: 5))
        let r = SavedAreaStore(file: f).all
        XCTAssertEqual(r.first?.name, "Durham"); XCTAssertEqual(r.first?.state, .complete)
    }

    // MARK: planner

    func cells() throws -> CellDirectory {
        var rows: [String] = []
        for x in 284...290 { for y in 400...410 { rows.append(#"{"key":"local/10/\#(x)/\#(y)","level":"local","zoom":10,"x":\#(x),"y":\#(y),"size":1000,"sha256":"h"}"#) } }
        rows.append(#"{"key":"hw/6/17/25","level":"hw","zoom":6,"x":17,"y":25,"size":5000,"sha256":"hh"}"#)
        let j = #"{"levels":{"local":{"zoom":10},"hw":{"zoom":6}},"cells":[\#(rows.joined(separator: ","))]}"#
        return try CellDirectory(json: Data(j.utf8))
    }

    func testAreaPlanCountsTilesAndCells() async throws {
        let plan = await OfflinePlanner.area(bbox: [-79.0, 35.9, -78.8, 36.1], cells: try cells(), tileLength: { _ in 100 }, maxZoom: 12)
        XCTAssertGreaterThan(plan.tileCount, 13)
        XCTAssertEqual(plan.tileBytes, plan.tileCount * 100)
        XCTAssertGreaterThan(plan.cellCount, 0)
        XCTAssertEqual(Set(plan.items.map(\.key)).count, plan.items.count)
    }

    func testTilesWithNoDataCostNothing() async {
        let plan = await OfflinePlanner.area(bbox: [-79, 35.9, -78.8, 36.1], cells: nil, tileLength: { $0.z.isMultiple(of: 2) ? nil : 50 }, maxZoom: 6)
        XCTAssertTrue(plan.items.allSatisfy { $0.bytes == 50 })
    }

    func testTripPlanInDrivingOrderKeepsRecordedCells() async throws {
        let line = [GeoPoint(lat: 36.0, lon: -78.9), GeoPoint(lat: 35.78, lon: -78.64)]
        let plan = await OfflinePlanner.trip(line: line, cells: try cells(), routeCellKeys: ["hw/6/17/25.cell.xz"], tileLength: { _ in 10 }, maxZoom: 10)
        let kms = plan.items.filter { $0.kind == .cell && $0.key.hasPrefix("local") }.map(\.km)
        XCTAssertEqual(kms, kms.sorted())
        XCTAssertTrue(plan.items.contains { $0.key == "hw/6/17/25" })
        XCTAssertGreaterThanOrEqual(plan.tileCount, 20)
    }

    func testCorridorSmallerThanItsBox() async {
        let line = [GeoPoint(lat: 35.0, lon: -80.8), GeoPoint(lat: 36.0, lon: -78.9)]
        let trip = await OfflinePlanner.trip(line: line, cells: nil, tileLength: { _ in 10 })
        let box = await OfflinePlanner.area(bbox: [-80.8, 35.0, -78.9, 36.0], cells: nil, tileLength: { _ in 10 })
        XCTAssertLessThan(trip.tileCount, box.tileCount)
    }
}

final class PinnedTileTests: XCTestCase {
    func testPinnedTileAnswersWithNoRemoteAndNoVersion() async {
        let c = TileDiskCache(directory: FileManager.default.temporaryDirectory.appending(path: "pt-" + UUID().uuidString),
                              pinnedDirectory: FileManager.default.temporaryDirectory.appending(path: "pp-" + UUID().uuidString))
        c.pin(TileID(z: 14, x: 1, y: 2).pinKey, Data([1, 2, 3])); c.pin(TileID(z: 14, x: 1, y: 3).pinKey, Data())
        let p = TileProvider(version: "pending", remote: nil, cache: c)
        if case .tile(let d, let s) = await p.tile(version: "pending", z: 14, x: 1, y: 2) { XCTAssertEqual(d, Data([1, 2, 3])); XCTAssertEqual(s, .pinned) } else { XCTFail() }
        if case .empty = await p.tile(version: "pending", z: 14, x: 1, y: 3) {} else { XCTFail("empty marker") }
        if case .unavailable = await p.tile(version: "pending", z: 14, x: 9, y: 9) {} else { XCTFail("unpinned, offline") }
        let st = await p.stats; XCTAssertEqual(st.pinned, 1); XCTAssertEqual(st.network, 0)
    }
}

final class UpdateAndDriveTests: XCTestCase {
    func testCellUpdateFetchesOnlyChangedHashes() throws {
        let j = #"{"levels":{"local":{"zoom":10}},"cells":[{"key":"local/10/1/1","level":"local","zoom":10,"x":1,"y":1,"size":5,"sha256":"a"},{"key":"local/10/1/2","level":"local","zoom":10,"x":1,"y":2,"size":5,"sha256":"NEW"}]}"#
        let u = OfflinePlanner.cellUpdate(saved: ["local/10/1/1": "a", "local/10/1/2": "b", "local/10/1/3": "c"], new: try CellDirectory(json: Data(j.utf8)))
        XCTAssertEqual(u, .init(unchanged: ["local/10/1/1"], changed: ["local/10/1/2"], removed: ["local/10/1/3"]))
    }

    /// A 300 km drive with the connection cut at the halfway point: jobs are in driving order, so what was fetched before the cut is a
    /// prefix, and the part of the road behind and just ahead of the car is on the phone.
    func testCutAtHalfwayLeavesTheRoadAheadOfTheCarOnThePhone() async {
        let d = OfflineTests.Disk()
        let jobs = (0..<75).map { d.job("c\($0)", km: Double($0) * 4, bytes: 1_000_000) }  // one 1 MB cell per 4 km
        let cutAt = 150.0, lead = 60.0  // the car is at 150 km when the signal goes; the fetcher is ahead by `lead` km
        let cut = jobs.map { j -> DownloadJob in
            var j = j
            let run = j.run
            j.run = { if j.km > cutAt + lead { throw URLError(.notConnectedToInternet) }; return try await run() }
            return j
        }
        let r = await OfflineDownloader.run(cut, policy: DownloadPolicy(maxParallel: 1, maxBytesPerMinute: 0), onExpensive: { false })
        let have = Set(d.have)
        XCTAssertFalse(r.complete)
        let covered = jobs.filter { have.contains($0.id) }.map(\.km).max() ?? 0
        XCTAssertGreaterThanOrEqual(covered, cutAt + lead - 4)
        XCTAssertEqual(have.count, jobs.filter { $0.km <= cutAt + lead }.count, "a prefix in driving order, nothing behind a gap")
    }

    /// Every job that started has ended and is counted when `run` returns, also when most of them were on the phone already.
    func testRunWaitsForEveryJob() async {
        for missing in [1, 3, 40, 160] {
            let lock = NSLock(), n = 216
            nonisolated(unsafe) var started = 0, ended = 0
            let jobs = (0..<n).map { i in
                DownloadJob(id: "\(i)", bytes: 420_000, km: Double(i * 20), have: { i < n - missing }, run: {
                    lock.withLock { started += 1 }
                    try? await Task.sleep(for: .milliseconds(20))
                    lock.withLock { ended += 1 }
                    return 420_000
                })
            }
            let r = await Task(priority: .userInitiated) { await OfflineDownloader.run(jobs, policy: DownloadPolicy(maxBytesPerMinute: 0), onExpensive: { false }, progress: { _ in }) }.value
            XCTAssertEqual(lock.withLock { [started, ended] }, [missing, missing], "\(missing) missing")
            XCTAssertEqual(r.done, missing); XCTAssertEqual(r.skipped, n - missing); XCTAssertEqual(r.bytes, missing * 420_000)
        }
    }

    // MARK: saves that only look complete

    /// Eight saves called complete, as an app finds them at launch: what is missing is told by the files, and nothing else is.
    func testMissingFilesOfACompleteSave() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let tk = ["t/14/1/2", "t/14/1/3"], ck = ["local/10/282/404", "hw/6/17/25"], sha = [ck[0]: "a", ck[1]: "b"]
        let plan = tk.map { SaveItem(kind: .tile, key: $0, tile: nil, path: nil, bytes: 9, km: 1, sha256: nil) } + ck.map { SaveItem(kind: .cell, key: $0, tile: nil, path: $0 + ".cell.xz", bytes: 5, km: 2, sha256: sha[$0]) }
        /// Pins `have` (key: size), opens the folders again as a new launch does, and returns what is missing.
        func check(_ have: [String: Int], plan p: [SaveItem], sha s: [String: String] = sha) -> [SaveItem] {
            let dir = root.appending(path: UUID().uuidString)
            func open(_ n: String) -> TileDiskCache { TileDiskCache(directory: dir.appending(path: "c" + n), pinnedDirectory: dir.appending(path: "p" + n)) }
            let (t, c) = (open("t"), open("c"))
            for (k, n) in have { XCTAssertTrue(k.hasPrefix("t/") ? t.pin(k, Data(count: n)) : c.pin("v1/" + k, Data(count: n))) }
            let a = SavedArea(name: "x", kind: .area, bbox: [0, 0, 1, 1], state: .complete, tileKeys: tk, cellKeys: ck.map { "v1/" + $0 }, cellSha: s, cellVersion: "v1")
            return a.missing(tiles: open("t"), cells: open("c"), plan: p)
        }
        let all = [tk[0]: 7, tk[1]: 0, ck[0]: 5, ck[1]: 5]  // an empty tile is "the basemap has no tile here"
        XCTAssertEqual(check(all, plan: plan), [])
        XCTAssertEqual(check(all, plan: []), [])                                                                          // no plan file
        XCTAssertEqual(Set(check([:], plan: plan)), Set(plan))                                                            // nothing at all
        XCTAssertEqual(check(all.filter { $0.key != tk[1] }, plan: plan), [plan[1]])
        XCTAssertEqual(check(all.filter { $0.key != ck[1] }, plan: plan), [plan[3]])
        XCTAssertEqual(check(all.merging([ck[0]: 3]) { $1 }, plan: plan), [plan[2]])                                      // cut short
        XCTAssertEqual(check(all.merging([ck[0]: 6]) { $1 }, plan: plan, sha: [ck[0]: "new", ck[1]: "b"]), [])            // updated since the plan
        let rebuilt = check([tk[0]: 7, ck[0]: 5], plan: [])
        XCTAssertEqual(rebuilt.map(\.key), [tk[1], ck[1]])
        XCTAssertEqual(rebuilt.first?.tile, TileID(z: 14, x: 1, y: 3)); XCTAssertEqual(rebuilt.last?.sha256, "b")
    }

    // MARK: the road cache's limit (#365)

    /// A trip larger than the limit stays whole while it is held; what is not part of it makes room; saved areas neither count nor go.
    func testATripIsNotDroppedAndSavesDoNotCount() {
        let root = FileManager.default.temporaryDirectory.appending(path: "hold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let c = TileDiskCache(directory: root.appending(path: "c"), limitBytes: 1000, pinnedDirectory: root.appending(path: "p"))
        for i in 0..<5 { XCTAssertTrue(c.pin("v/saved\(i)", Data(count: 900))) }
        XCTAssertEqual(c.totalBytes, 0); XCTAssertEqual(c.pinnedBytes, 4500)
        for i in 0..<9 { c.put("v/old\(i)", Data(count: 100)) }
        XCTAssertEqual(c.count, 9, "saved areas take nothing from the limit")
        let trip = (0..<20).map { "v/trip\($0)" }
        c.hold(Set(trip))
        for k in trip { c.put(k, Data(count: 100)) }  // nearest first, twice the limit
        for k in trip { XCTAssertTrue(c.contains(k), k) }
        XCTAssertFalse((0..<9).contains { c.contains("v/old\($0)") })
        c.hold([])  // the trip is over
        XCTAssertLessThanOrEqual(c.totalBytes, 1000)
        XCTAssertTrue(c.contains("v/trip19"))
        XCTAssertEqual(c.pinnedCount, 5); for i in 0..<5 { XCTAssertEqual(c.getPinned("v/saved\(i)")?.count, 900) }
    }
}
