// Fetching cells over HTTPS from the bucket that holds them (the same R2 bucket as the map tiles), with a folder on disk as the cache.
#if canImport(Darwin)
import Foundation

/// Fetches `<base>/<path>` (cells.json and the `.cell.xz` files of docs/interfaces/graph_cells.md). A file already in `cacheDir` is read
/// from there; a fetched one is written there before it is returned, so a cell is downloaded once. Blocking: the corridor loop runs on
/// the routing queue, never on the main thread. It is **not yet wired to the app's cached tile reader** (WW-18's `TileCache`, which is a
/// MapLibre URL protocol): that is the integration still to do when the app routes from cells. This type has no app dependencies so the engine tests run it
/// against a `file:` URL.
public final class HTTPCellFetcher: CellFetcher {
    public let base: URL, cacheDir: URL
    let session: URLSession
    public private(set) var networkBytes = 0, cacheHits = 0

    public init(base: URL, cacheDir: URL, session: URLSession = .shared) {
        self.base = base; self.cacheDir = cacheDir; self.session = session
    }

    public func fetch(_ path: String) throws -> Data {
        let local = cacheDir.appendingPathComponent(path)
        if let d = try? Data(contentsOf: local) { cacheHits += 1; return d }
        var result: Result<Data, Error> = .failure(CellError.io("no response for \(path)"))
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: base.appendingPathComponent(path)) { data, response, error in
            if let e = error { result = .failure(e) }
            else if let h = response as? HTTPURLResponse, h.statusCode != 200 { result = .failure(CellError.io("HTTP \(h.statusCode) for \(path)")) }
            else if let d = data { result = .success(d) }
            done.signal()
        }.resume()
        done.wait()
        let data = try result.get()
        networkBytes += data.count
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: local, options: .atomic)
        return data
    }
}
#endif
