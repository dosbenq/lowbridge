// Reader for one graph cell file (docs/interfaces/graph_cells.md, v1): container, JSON header, raw and delta-coded arrays.
import Foundation

public enum CellError: Error, Equatable, CustomStringConvertible {
    case notACell, unsupportedMajor(UInt16), truncated, badArray(String), missingArray(String), io(String), unsupportedCompression, corrupt(String)
    public var description: String {
        switch self {
        case .notACell: return "not a cell file"
        case .unsupportedMajor(let m): return "cell format major \(m) is not supported (this reader reads \(CellFile.supportedMajor))"
        case .truncated: return "cell file is truncated"
        case .badArray(let n): return "cell array \(n) is damaged"
        case .missingArray(let n): return "cell array \(n) is missing"
        case .io(let m): return m
        case .unsupportedCompression: return "xz decoding is not available on this platform"
        case .corrupt(let m): return "cell data is damaged: \(m)"
        }
    }
}

/// One decoded cell (a main `.cell` file). Arrays are decoded on request; `dv` arrays (delta, zigzag varint) cost one pass over the bytes.
public final class CellFile {
    public static let supportedMajor: UInt16 = 1
    public let major: UInt16, minor: UInt16
    public let meta: [String: Any]
    let data: Data
    let base: Int
    let table: [String: (dtype: String, shape: [Int], off: Int, enc: String, nbytes: Int)]

    public var level: String { meta["level"] as? String ?? "" }
    public var zoom: Int { (meta["zoom"] as? NSNumber)?.intValue ?? -1 }
    public var x: Int { (meta["x"] as? NSNumber)?.intValue ?? -1 }
    public var y: Int { (meta["y"] as? NSNumber)?.intValue ?? -1 }
    public var nodeCount: Int { (meta["nodes"] as? NSNumber)?.intValue ?? 0 }
    public var edgeCount: Int { (meta["edges"] as? NSNumber)?.intValue ?? 0 }
    public var byteCount: Int { data.count }

    public init(_ data: Data) throws {
        let data = data.startIndex == 0 ? data : Data(data)  // indices from 0; a copy would pull a memory-mapped cell into memory
        guard data.count >= 12, data.prefix(4) == Data("LBCL".utf8) else { throw CellError.notACell }
        func u16(_ o: Int) -> UInt16 { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt16.self) } }
        func u32(_ o: Int) -> UInt32 { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) } }
        major = u16(4); minor = u16(6)
        guard major == CellFile.supportedMajor else { throw CellError.unsupportedMajor(major) }
        let hl = Int(u32(8))
        guard 12 + hl <= data.count else { throw CellError.truncated }
        guard let h = try? JSONSerialization.jsonObject(with: data.subdata(in: 12..<(12 + hl))) as? [String: Any],
              let metaObj = h["meta"] as? [String: Any], let rows = h["arrays"] as? [[Any]] else { throw CellError.notACell }
        var t: [String: (dtype: String, shape: [Int], off: Int, enc: String, nbytes: Int)] = [:]
        for r in rows {
            guard r.count == 6, let name = r[0] as? String, let dt = r[1] as? String, let shape = (r[2] as? [NSNumber])?.map({ $0.intValue }),
                  let off = (r[3] as? NSNumber)?.intValue, let enc = r[4] as? String, let nb = (r[5] as? NSNumber)?.intValue,
                  off >= 0, nb >= 0, 12 + hl + off + nb <= data.count else { throw CellError.truncated }
            t[name] = (dt, shape, off, enc, nb)
        }
        self.data = data; base = 12 + hl; table = t; meta = metaObj
    }

    public func has(_ name: String) -> Bool { table[name] != nil }

    func shape(_ name: String) -> [Int] { table[name]?.shape ?? [] }
    func count(_ name: String) -> Int { shape(name).reduce(1, *) }

    /// The array as integers of type T (raw arrays are copied, `dv` arrays decoded: running sum of zigzag varints along axis 0).
    public func array<T: FixedWidthInteger>(_ name: String, as _: T.Type) throws -> [T] {
        guard let e = table[name] else { throw CellError.missingArray(name) }
        let n = e.shape.reduce(1, *), size = MemoryLayout<T>.size
        if n == 0 { return [] }
        switch e.enc {
        case "raw":
            guard e.nbytes == n * size else { throw CellError.badArray(name) }
            return data.withUnsafeBytes { raw in
                [T](unsafeUninitializedCapacity: n) { buf, c in
                    memcpy(buf.baseAddress!, raw.baseAddress! + base + e.off, n * size)
                    c = n
                }
            }
        case "dv":
            let cols = e.shape.count > 1 ? e.shape[1] : 1
            return try data.withUnsafeBytes { raw in
                let p = raw.baseAddress!.assumingMemoryBound(to: UInt8.self) + base + e.off
                var out = [T](repeating: 0, count: n)
                var acc = [Int64](repeating: 0, count: cols)
                var i = 0, pos = 0
                while i < n {
                    var z: UInt64 = 0, shift: UInt64 = 0
                    while true {
                        guard pos < e.nbytes, shift < 70 else { throw CellError.badArray(name) }
                        let b = p[pos]; pos += 1
                        z |= UInt64(b & 0x7F) << shift
                        if b < 0x80 { break }
                        shift += 7
                    }
                    let d = Int64(bitPattern: z >> 1) ^ -Int64(bitPattern: z & 1)
                    let c = i % cols
                    acc[c] &+= d
                    out[i] = T(truncatingIfNeeded: acc[c])
                    i += 1
                }
                guard pos == e.nbytes else { throw CellError.badArray(name) }
                return out
            }
        default: throw CellError.badArray(name)
        }
    }

    /// Raw bytes of an array (any dtype), for tables the join copies record by record (`conds`, `weeks`, `feat`).
    public func bytes(_ name: String) throws -> [UInt8] {
        guard let e = table[name] else { throw CellError.missingArray(name) }
        guard e.enc == "raw" else { throw CellError.badArray(name) }
        return data.withUnsafeBytes { Array(UnsafeRawBufferPointer(rebasing: $0[(base + e.off)..<(base + e.off + e.nbytes)])) }
    }
}
