import Compression
import Foundation

/// Compressed downloads (#183): how a region file is stored on the server, and the streaming decoder that turns it
/// back into the file the manifest's `sha256` describes. Uses only the system Compression framework.

/// The container of a compressed file in the manifest (`encoding`).
public enum FileEncoding: String, Codable, Sendable {
    /// LZMA2 in an `.xz` container, which is what `COMPRESSION_LZMA` decodes and Python's `lzma` module writes.
    case xz
}

public enum DecodeFailure: Error, Equatable, LocalizedError {
    case corrupt, truncated, trailingData, io(String)
    public var errorDescription: String? {
        switch self {
        case .corrupt: "compressed data is damaged"
        case .truncated: "compressed data ends early"
        case .trailingData: "unexpected data after the end of the compressed stream"
        case .io(let m): m
        }
    }
}

/// Incremental decoder: feed compressed bytes in pieces of any size, receive decompressed bytes through `sink`.
/// Nothing but one 1 MB output buffer is held, so a 280 MB file decodes in constant memory.
public final class StreamDecoder {
    private let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    private let out = UnsafeMutablePointer<UInt8>.allocate(capacity: StreamDecoder.chunk)
    private static let chunk = 1 << 20
    private var ended = false
    public private(set) var outputBytes: Int64 = 0

    public init(_ encoding: FileEncoding) throws {
        // The stream's src and dst pointers are set before the first process call; init needs valid memory only.
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else { throw DecodeFailure.corrupt }
        stream.pointee.dst_ptr = out; stream.pointee.dst_size = Self.chunk
        stream.pointee.src_size = 0
    }

    deinit { compression_stream_destroy(stream); stream.deallocate(); out.deallocate() }

    /// Decodes `input`; `finish` must be true with the last piece. Throws `trailingData` if bytes follow the end of the
    /// stream and `corrupt` on a damaged stream (the xz check catches flipped bits). A stream that ends early when `finish`
    /// is set is reported by the framework as an error, so it surfaces as `corrupt` (or `truncated`); callers that know the
    /// expected size (`RegionPaths.accept` checks `compressed_size` first) tell the two apart.
    public func write(_ input: Data, finish: Bool = false, sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var dummy: UInt8 = 0
            let base = raw.bindMemory(to: UInt8.self).baseAddress ?? withUnsafeMutablePointer(to: &dummy) { UnsafePointer($0) }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            if ended { if raw.count > 0 { throw DecodeFailure.trailingData }; return }
            while true {
                let status = compression_stream_process(stream, finish ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                let produced = Self.chunk - stream.pointee.dst_size
                if produced > 0 { outputBytes += Int64(produced); try sink(UnsafeRawBufferPointer(start: out, count: produced)) }
                stream.pointee.dst_ptr = out; stream.pointee.dst_size = Self.chunk
                switch status {
                case COMPRESSION_STATUS_END:
                    ended = true
                    if stream.pointee.src_size > 0 { throw DecodeFailure.trailingData }
                    return
                case COMPRESSION_STATUS_ERROR: throw DecodeFailure.corrupt
                default:
                    // OK: all input consumed (src_size 0) or output full. Loop only while the decoder still has input to chew.
                    if stream.pointee.src_size == 0 && produced < Self.chunk { if finish { throw DecodeFailure.truncated }; return }
                }
            }
        }
    }

    public var isComplete: Bool { ended }

    /// Decodes the whole file at `src` into a new file at `dst` (replacing it), reading 1 MB at a time. The caller checks size and sha256.
    public static func decodeFile(_ src: URL, to dst: URL, encoding: FileEncoding) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dst)
        guard fm.createFile(atPath: dst.path, contents: nil) else { throw DecodeFailure.io("cannot create \(dst.lastPathComponent)") }
        do {
            let r = try FileHandle(forReadingFrom: src), w = try FileHandle(forWritingTo: dst)
            defer { try? r.close(); try? w.close() }
            let d = try StreamDecoder(encoding)
            var finished = false
            while !finished {
                let piece = try r.read(upToCount: 1 << 20) ?? Data()
                finished = piece.isEmpty
                try d.write(piece, finish: finished) { try w.write(contentsOf: Data(bytes: $0.baseAddress!, count: $0.count)) }
            }
            guard d.isComplete else { throw DecodeFailure.truncated }
        } catch {
            try? fm.removeItem(at: dst)
            throw error
        }
    }
}
