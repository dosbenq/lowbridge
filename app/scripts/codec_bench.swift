// Measures the Compression framework codecs on a file: size ratio and decode speed (memory-mapped, streamed in 1 MB pieces).
//   swiftc -O app/scripts/codec_bench.swift -o /tmp/codec_bench && /tmp/codec_bench <file> lzfse|lzma|zlib|lz4 [decode <encoded-file>]
// Encoding: <file> is compressed (timed) and decoded back. With `decode`, an externally made file (e.g. Python's .xz) is decoded.
import Compression
import CryptoKit
import Foundation

func run(_ algo: compression_algorithm, _ op: compression_stream_operation, _ input: Data, sink: (UnsafeBufferPointer<UInt8>) -> Void) -> Bool {
    let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 20); defer { dst.deallocate() }
    let s = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1); defer { s.deallocate() }
    var dummy: UInt8 = 0
    guard compression_stream_init(s, op, algo) == COMPRESSION_STATUS_OK else { return false }
    defer { compression_stream_destroy(s) }
    return input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
        let base = raw.bindMemory(to: UInt8.self).baseAddress ?? withUnsafePointer(to: &dummy) { $0 }
        s.pointee.src_ptr = base; s.pointee.src_size = 0; s.pointee.dst_ptr = dst; s.pointee.dst_size = 1 << 20
        var off = 0
        while true {
            if s.pointee.src_size == 0 && off < input.count {
                let n = min(1 << 20, input.count - off)
                s.pointee.src_ptr = base + off; s.pointee.src_size = n; off += n
            }
            let flags: Int32 = off >= input.count ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let st = compression_stream_process(s, flags)
            let produced = (1 << 20) - s.pointee.dst_size
            if produced > 0 { sink(UnsafeBufferPointer(start: dst, count: produced)) }
            s.pointee.dst_ptr = dst; s.pointee.dst_size = 1 << 20
            if st == COMPRESSION_STATUS_END { return true }
            if st == COMPRESSION_STATUS_ERROR { return false }
        }
    }
}

let a = CommandLine.arguments
let algo: compression_algorithm = ["lzfse": COMPRESSION_LZFSE, "lzma": COMPRESSION_LZMA, "zlib": COMPRESSION_ZLIB, "lz4": COMPRESSION_LZ4][a[2]]!
let raw = try Data(contentsOf: URL(fileURLWithPath: a[1]), options: .alwaysMapped)
var enc: Data
if a.count > 4 && a[3] == "decode" {
    enc = try Data(contentsOf: URL(fileURLWithPath: a[4]), options: .alwaysMapped)
} else {
    enc = Data(); let t = Date()
    guard run(algo, COMPRESSION_STREAM_ENCODE, raw, sink: { enc.append($0) }) else { print("encode failed"); exit(1) }
    print("\(a[2]) encode \(raw.count) -> \(enc.count) (\(String(format: "%.1f", 100 * Double(enc.count) / Double(raw.count)))%) in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
}
var h = SHA256(); var n = 0; let t = Date()
guard run(algo, COMPRESSION_STREAM_DECODE, enc, sink: { h.update(bufferPointer: UnsafeRawBufferPointer($0)); n += $0.count }) else { print("decode failed after \(n) bytes"); exit(1) }
let dt = Date().timeIntervalSince(t)
var h2 = SHA256(); h2.update(data: raw)
let ok = h.finalize().elementsEqual(h2.finalize())
print("\(a[2]) decode \(enc.count) -> \(n) bytes in \(String(format: "%.2f", dt)) s (\(String(format: "%.0f", Double(n) / dt / 1e6)) MB/s out), matches original: \(ok)")
