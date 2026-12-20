import Foundation

/// A shared trip file that could not be read at all. Bad content is reported as the `TripError` or `DecodingError`
/// that `Trip.decode(_:)` throws, exactly as for a trip in the store.
public enum TripImportError: Error, Equatable {
    /// The file or URL could not be read. `message` is the system's description.
    case unreadable(String)
}

/// What an import did with the trip.
public enum TripImportOutcome: Equatable, Sendable {
    /// Saved under its own id.
    case imported(Trip)
    /// The id was already in the store, so the trip was saved under a fresh id. `originalID` is the id in the file.
    case importedAsCopy(Trip, originalID: String)

    /// The trip as saved in the store.
    public var trip: Trip {
        switch self {
        case .imported(let t), .importedAsCopy(let t, _): return t
        }
    }
}

/// Reads a `.lowbridgetrip` file (or any `lowbridge.trip.v1` JSON) and puts it into a `TripStore`.
public enum TripImport {
    /// Validates exactly like a stored trip: `Trip.decode(_:)` (schema, version, ids, dates, coordinates, numbers, days, legs).
    public static func read(_ data: Data) throws -> Trip {
        try Trip.decode(data)
    }

    /// Reads a file or other URL, then validates it. Works for a file URL from the document picker or share sheet
    /// and for a file the app has copied into its container. Throws `TripImportError.unreadable` if the bytes cannot be read.
    public static func read(from url: URL) throws -> Trip {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw TripImportError.unreadable(error.localizedDescription)
        }
        return try read(data)
    }

    /// Validates, then saves into `store`. If a trip with the same id is already there, or a file with that name
    /// exists but cannot be read, the trip is saved under a fresh id instead. Nothing is overwritten.
    ///
    /// - Parameter makeID: source of fresh ids; tests pass a fixed sequence. Ids are checked against the store and retried.
    public static func importTrip(_ trip: Trip, into store: TripStore, makeID: () -> String = { UUID().uuidString }) throws -> TripImportOutcome {
        try trip.validate()
        guard try idIsTaken(trip.id, in: store) else {
            try store.save(trip)
            return .imported(trip)
        }
        var copy = trip
        repeat {
            copy.id = makeID()
        } while try idIsTaken(copy.id, in: store) || !Trip.isSafeID(copy.id)
        try store.save(copy)
        return .importedAsCopy(copy, originalID: trip.id)
    }

    /// Reads `data`, then imports it as in `importTrip(_:into:makeID:)`.
    public static func importData(_ data: Data, into store: TripStore, makeID: () -> String = { UUID().uuidString }) throws -> TripImportOutcome {
        try importTrip(try read(data), into: store, makeID: makeID)
    }

    /// Reads the file or URL, then imports it as in `importTrip(_:into:makeID:)`.
    public static func importFile(at url: URL, into store: TripStore, makeID: () -> String = { UUID().uuidString }) throws -> TripImportOutcome {
        try importTrip(try read(from: url), into: store, makeID: makeID)
    }

    /// True if a file for `id` exists in the store, whether or not it reads. An unreadable file keeps its id taken, so it is never overwritten.
    private static func idIsTaken(_ id: String, in store: TripStore) throws -> Bool {
        do {
            _ = try store.load(id: id)
            return true
        } catch TripStoreError.notFound {
            return false
        } catch TripStoreError.badID {
            return false
        } catch {
            return true
        }
    }
}
