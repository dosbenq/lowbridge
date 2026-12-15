import Foundation

/// The motion log of record mode (LB-070): JSON Lines, one record per line, written on the device and read back for
/// replay into the lane-change detector and the lane estimator. Format: `docs/interfaces/lane_change.md`.
///
/// Times are seconds since the recording started (one clock for motion, GPS and marks). The header carries the start
/// date, the sample rate and whether positions were kept; there is no device name, identifier or account in the file.
/// With `positions` off, location lines keep only speed, course and their accuracies (enough for the detector).
public enum MotionLog {
    public static let format = "lowbridge-motion"
    public static let version = 1

    public struct Header: Codable, Sendable, Equatable {
        public var format = MotionLog.format
        public var version = MotionLog.version
        public var started: Date
        public var motionHz: Double
        public var positions: Bool
        public var note: String?
        public init(started: Date, motionHz: Double, positions: Bool, note: String? = nil) {
            self.started = started; self.motionHz = motionHz; self.positions = positions; self.note = note
        }
    }

    /// One `CMDeviceMotion` sample, device frame: rotation rate (rad/s), gravity and user acceleration (g),
    /// attitude quaternion (x, y, z, w) in CoreMotion's reference frame.
    public struct Motion: Sendable, Equatable {
        public var t: Double
        public var rotationRate: SIMD3<Double>
        public var gravity: SIMD3<Double>
        public var userAcceleration: SIMD3<Double>
        public var attitude: SIMD4<Double>?
        public init(t: Double, rotationRate: SIMD3<Double>, gravity: SIMD3<Double>,
                    userAcceleration: SIMD3<Double> = .zero, attitude: SIMD4<Double>? = nil) {
            self.t = t; self.rotationRate = rotationRate; self.gravity = gravity
            self.userAcceleration = userAcceleration; self.attitude = attitude
        }
    }

    /// One location fix. Negative values mean "not valid", as in CoreLocation. Latitude and longitude are nil when the
    /// recording was made without positions.
    public struct Location: Sendable, Equatable {
        public var t: Double
        public var latitude: Double?, longitude: Double?
        public var accuracy: Double
        public var speed: Double, speedAccuracy: Double
        public var course: Double, courseAccuracy: Double
        public init(t: Double, latitude: Double?, longitude: Double?, accuracy: Double, speed: Double,
                    speedAccuracy: Double = -1, course: Double = -1, courseAccuracy: Double = -1) {
            self.t = t; self.latitude = latitude; self.longitude = longitude; self.accuracy = accuracy
            self.speed = speed; self.speedAccuracy = speedAccuracy; self.course = course; self.courseAccuracy = courseAccuracy
        }
    }

    /// Something the user tapped during the recording: "left" or "right" for a lane change they saw (ground truth),
    /// or any other label (for example "pause" when the app went to the background).
    public struct Mark: Sendable, Equatable {
        public var t: Double
        public var label: String
        public init(t: Double, label: String) { self.t = t; self.label = label }
    }

    public enum Record: Sendable, Equatable {
        case header(Header), motion(Motion), location(Location), mark(Mark)
    }

    // MARK: Encoding

    /// One line (without the newline). Motion lines are written by hand: about 50 a second, so no JSONEncoder.
    public static func line(_ r: Record) -> String {
        switch r {
        case .header(let h):
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = .sortedKeys
            let body = String(decoding: (try? enc.encode(h)) ?? Data(), as: UTF8.self)
            return "{\"k\":\"h\"," + body.dropFirst()
        case .motion(let m):
            var s = "{\"k\":\"m\",\"t\":\(f(m.t, 4)),\"r\":\(v(m.rotationRate, 5)),\"g\":\(v(m.gravity, 5)),\"a\":\(v(m.userAcceleration, 4))"
            if let q = m.attitude { s += ",\"q\":[\(f(q.x, 5)),\(f(q.y, 5)),\(f(q.z, 5)),\(f(q.w, 5))]" }
            return s + "}"
        case .location(let l):
            var s = "{\"k\":\"l\",\"t\":\(f(l.t, 3))"
            if let lat = l.latitude, let lon = l.longitude { s += ",\"lat\":\(f(lat, 7)),\"lon\":\(f(lon, 7))" }
            s += ",\"acc\":\(f(l.accuracy, 1)),\"spd\":\(f(l.speed, 2)),\"sacc\":\(f(l.speedAccuracy, 2))"
            s += ",\"crs\":\(f(l.course, 1)),\"cacc\":\(f(l.courseAccuracy, 1))}"
            return s
        case .mark(let m):
            let label = String(decoding: (try? JSONEncoder().encode(m.label)) ?? Data("\"\"".utf8), as: UTF8.self)
            return "{\"k\":\"e\",\"t\":\(f(m.t, 3)),\"label\":\(label)}"
        }
    }

    private static func f(_ x: Double, _ digits: Int) -> String {
        guard x.isFinite else { return "-1" }
        var s = String(format: "%.\(digits)f", x)
        if s.contains(".") {  // trim trailing zeros to keep the file small
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }
    private static func v(_ x: SIMD3<Double>, _ d: Int) -> String { "[\(f(x.x, d)),\(f(x.y, d)),\(f(x.z, d))]" }

    // MARK: Decoding

    public enum ReadError: Error, Equatable { case notAMotionLog, newerVersion(Int) }

    /// Parses one line. Returns nil for a blank, unknown or damaged line (a log cut off mid-line by a crash still reads).
    public static func parse(_ line: Substring) -> Record? {
        guard let data = line.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let k = o["k"] as? String else { return nil }
        func d(_ key: String) -> Double? { (o[key] as? NSNumber)?.doubleValue }
        func v3(_ key: String) -> SIMD3<Double>? {
            guard let a = o[key] as? [NSNumber], a.count == 3 else { return nil }
            return SIMD3(a[0].doubleValue, a[1].doubleValue, a[2].doubleValue)
        }
        switch k {
        case "h":
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            return (try? dec.decode(Header.self, from: data)).map(Record.header)
        case "m":
            guard let t = d("t"), let r = v3("r"), let g = v3("g") else { return nil }
            var q: SIMD4<Double>?
            if let a = o["q"] as? [NSNumber], a.count == 4 {
                q = SIMD4(a[0].doubleValue, a[1].doubleValue, a[2].doubleValue, a[3].doubleValue)
            }
            return .motion(Motion(t: t, rotationRate: r, gravity: g, userAcceleration: v3("a") ?? .zero, attitude: q))
        case "l":
            guard let t = d("t") else { return nil }
            return .location(Location(t: t, latitude: d("lat"), longitude: d("lon"), accuracy: d("acc") ?? -1,
                                      speed: d("spd") ?? -1, speedAccuracy: d("sacc") ?? -1,
                                      course: d("crs") ?? -1, courseAccuracy: d("cacc") ?? -1))
        case "e":
            guard let t = d("t"), let label = o["label"] as? String else { return nil }
            return .mark(Mark(t: t, label: label))
        default:
            return nil
        }
    }

    /// A whole log in memory, records in file order.
    public struct Contents: Sendable {
        public var header: Header
        public var motion: [Motion] = []
        public var locations: [Location] = []
        public var marks: [Mark] = []
        public var damagedLines = 0

        public var duration: Double { max(motion.last?.t ?? 0, locations.last?.t ?? 0) }

        /// Detector samples: each motion sample with the latest valid GPS speed (the same feed the app uses live).
        public func detectorSamples() -> [LaneChangeDetector.Sample] {
            var j = -1
            var speed: Double?
            return motion.map { m in
                while j + 1 < locations.count, locations[j + 1].t <= m.t {
                    j += 1
                    if locations[j].speed >= 0 { speed = locations[j].speed }
                }
                return LaneChangeDetector.Sample(t: m.t, rotationRate: m.rotationRate, gravity: m.gravity, speed: speed)
            }
        }

        /// Replays the log through a detector.
        public func laneChanges(config: LaneChangeDetector.Config = .init()) -> [LaneChangeDetector.Event] {
            var d = LaneChangeDetector(config: config)
            return detectorSamples().compactMap { d.push($0) }
        }

        /// The passenger's "left" and "right" marks as ground truth. A mark is tapped during or just after the change,
        /// so the truth window is the `before` seconds leading up to the tap.
        public func markedLaneChanges(before: Double = 8) -> [SyntheticMotion.Truth] {
            marks.compactMap { m in
                guard let dir = LaneChangeDetector.Direction(rawValue: m.label) else { return nil }
                return SyntheticMotion.Truth(start: m.t - before, end: m.t, direction: dir, lanes: 1)
            }
        }
    }

    public static func read(_ text: String) throws -> Contents {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).makeIterator()
        guard let first = lines.next(), case .header(let h)? = parse(first), h.format == format else { throw ReadError.notAMotionLog }
        if h.version > version { throw ReadError.newerVersion(h.version) }
        var c = Contents(header: h)
        while let l = lines.next() {
            switch parse(l) {
            case .motion(let m)?: c.motion.append(m)
            case .location(let x)?: c.locations.append(x)
            case .mark(let m)?: c.marks.append(m)
            case .header?: c.damagedLines += 1
            case nil: c.damagedLines += 1
            }
        }
        return c
    }

    public static func read(contentsOf url: URL) throws -> Contents {
        try read(String(decoding: Data(contentsOf: url), as: UTF8.self))
    }

    /// Appends records to a file, buffered; `flush` about once a second. Not thread-safe: use from one queue.
    public final class Writer: @unchecked Sendable {  // handed to one queue and used only there
        public let url: URL
        public let header: Header
        private let handle: FileHandle
        private var buffer = Data()
        public private(set) var bytes = 0

        /// Creates the file (failing if it exists) and writes the header.
        public init(url: URL, header: Header) throws {
            self.url = url
            self.header = header
            guard !FileManager.default.fileExists(atPath: url.path),
                  FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            handle = try FileHandle(forWritingTo: url)
            append(.header(header))
            try flush()
        }

        public func append(_ r: Record) {
            buffer.append(contentsOf: Array((MotionLog.line(r) + "\n").utf8))
        }

        public func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            bytes += buffer.count
            buffer.removeAll(keepingCapacity: true)
        }

        public func close() throws {
            try flush()
            try handle.close()
        }
    }
}
