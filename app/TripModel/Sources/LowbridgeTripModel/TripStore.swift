import Foundation

/// A trip file that could not be read; listing skips it and reports it here.
public struct TripLoadFailure: Equatable, Sendable {
    public var fileName: String
    public var message: String
    public init(fileName: String, message: String) {
        self.fileName = fileName
        self.message = message
    }
}

public struct TripListing: Equatable, Sendable {
    /// Readable trips, most recently updated first.
    public var trips: [Trip]
    /// Files skipped because they are corrupt or invalid.
    public var failures: [TripLoadFailure]
    public init(trips: [Trip], failures: [TripLoadFailure]) {
        self.trips = trips
        self.failures = failures
    }
}

public enum TripStoreError: Error, Equatable {
    case notFound(String)
    case badID(String)
}

public protocol TripStore {
    func list() throws -> TripListing
    func load(id: String) throws -> Trip
    /// Validates, then writes atomically (replacing any trip with the same id).
    func save(_ trip: Trip) throws
    func delete(id: String) throws
}

/// Stores each trip as `<directory>/<id>.json`. The app passes `Documents/trips`; tests pass a temp directory.
public struct FileTripStore: TripStore {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public static func documents(in documents: URL) -> FileTripStore {
        FileTripStore(directory: documents.appendingPathComponent("trips", isDirectory: true))
    }

    public func url(for id: String) throws -> URL {
        guard Trip.isSafeID(id) else { throw TripStoreError.badID(id) }
        return directory.appendingPathComponent(id + ".json")
    }

    public func list() throws -> TripListing {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return TripListing(trips: [], failures: []) }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var trips: [Trip] = []
        var failures: [TripLoadFailure] = []
        for f in files {
            do {
                let t = try Trip.decode(Data(contentsOf: f))
                guard t.id + ".json" == f.lastPathComponent else {
                    throw TripError.badID("\(t.id) does not match file name")
                }
                trips.append(t)
            } catch {
                failures.append(TripLoadFailure(fileName: f.lastPathComponent, message: String(describing: error)))
            }
        }
        trips.sort { $0.updated != $1.updated ? $0.updated > $1.updated : $0.id < $1.id }
        return TripListing(trips: trips, failures: failures)
    }

    public func load(id: String) throws -> Trip {
        let u = try url(for: id)
        guard FileManager.default.fileExists(atPath: u.path) else { throw TripStoreError.notFound(id) }
        return try Trip.decode(Data(contentsOf: u))
    }

    public func save(_ trip: Trip) throws {
        let u = try url(for: trip.id)
        let data = try trip.encoded()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: u, options: .atomic)
    }

    public func delete(id: String) throws {
        let u = try url(for: id)
        guard FileManager.default.fileExists(atPath: u.path) else { throw TripStoreError.notFound(id) }
        try FileManager.default.removeItem(at: u)
    }
}
