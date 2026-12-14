// LB-003 step 3b: plain bidirectional Dijkstra in Swift (binary heap, no preprocessing).
//
// Build: swiftc -O scripts/stage0/lb-003/bidij.swift -o data/lb003/bidij_swift
// Run:   data/lb003/bidij_swift <graph.bin> <pairs.bin> <out.csv> [n_trips|0=load only]
//
// Same algorithm as bidij.py: expand the side whose heap top is smaller
// (ties -> forward), lazy deletion, mu = min(mu, d + w + dist_other[v]) on every
// relaxed edge, stop when topF + topB >= mu. settled = non-stale pops (both sides).
import Foundation

let INF: UInt64 = UInt64.max / 4

struct Entry { var key: UInt64; var node: UInt32 }

struct MinHeap {
    var a: [Entry] = []
    init(capacity: Int) { a.reserveCapacity(capacity) }
    var isEmpty: Bool { a.isEmpty }
    var topKey: UInt64 { a[0].key }
    mutating func clear() { a.removeAll(keepingCapacity: true) }
    mutating func push(_ e: Entry) {
        a.append(e)
        var i = a.count - 1
        while i > 0 {
            let p = (i - 1) >> 1
            if a[p].key <= e.key { break }
            a[i] = a[p]; i = p
        }
        a[i] = e
    }
    mutating func pop() -> Entry {
        let top = a[0]
        let last = a.removeLast()
        let n = a.count
        if n > 0 {
            var i = 0
            while true {
                var c = 2 * i + 1
                if c >= n { break }
                if c + 1 < n && a[c + 1].key < a[c].key { c += 1 }
                if a[c].key >= last.key { break }
                a[i] = a[c]; i = c
            }
            a[i] = last
        }
        return top
    }
}

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

let args = CommandLine.arguments
guard args.count >= 4 else { print("usage: bidij_swift graph.bin pairs.bin out.csv [n]"); exit(2) }
let nTrips = args.count > 4 ? Int(args[4])! : 1000

let t0 = now()
// Read each section straight into its array (no intermediate whole-file buffer,
// so peak RSS ~ the arrays themselves).
guard let fh = fopen(args[1], "rb") else { print("cannot open graph"); exit(1) }
var hdr = [UInt32](repeating: 0, count: 4)
precondition(fread(&hdr, 4, 4, fh) == 4)
precondition(hdr[0] == 0x3147424C, "bad magic")  // "LBG1" little-endian
let n = Int(hdr[2]), m = Int(hdr[3])
func take(_ count: Int) -> [UInt32] {
    [UInt32](unsafeUninitializedCapacity: count) { buf, init_ in
        precondition(fread(buf.baseAddress!, 4, count, fh) == count)
        init_ = count
    }
}
let fo = take(n + 1), ft = take(m), fw = take(m)
let ro = take(n + 1), rt = take(m), rw = take(m)
fclose(fh)
var df = [UInt64](repeating: INF, count: n)
var db = [UInt64](repeating: INF, count: n)
let loadNs = now() - t0
print("swift load n=\(n) m=\(m) load_s=\(String(format: "%.4f", Double(loadNs) / 1e9))")
if nTrips == 0 { exit(0) }

let pdata = try! Data(contentsOf: URL(fileURLWithPath: args[2]))
var pairs = [(UInt32, UInt32)]()
pdata.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
    let c = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
    for i in 0..<c {
        pairs.append((raw.loadUnaligned(fromByteOffset: 4 + 8 * i, as: UInt32.self),
                      raw.loadUnaligned(fromByteOffset: 8 + 8 * i, as: UInt32.self)))
    }
}

var hf = MinHeap(capacity: 1 << 16), hb = MinHeap(capacity: 1 << 16)
var touched = [UInt32](); touched.reserveCapacity(1 << 16)

// Graph arrays passed as parameters and state as inout (not top-level globals),
// so the optimizer can skip global-access / exclusivity overhead.
func query(_ s: Int, _ t: Int,
           _ fo: [UInt32], _ ft: [UInt32], _ fw: [UInt32],
           _ ro: [UInt32], _ rt: [UInt32], _ rw: [UInt32],
           _ df: inout [UInt64], _ db: inout [UInt64],
           _ hf: inout MinHeap, _ hb: inout MinHeap, _ touched: inout [UInt32]) -> (UInt64, Int) {
    if s == t { return (0, 0) }
    hf.clear(); hb.clear()
    df[s] = 0; db[t] = 0
    touched.append(UInt32(s)); touched.append(UInt32(t))
    hf.push(Entry(key: 0, node: UInt32(s))); hb.push(Entry(key: 0, node: UInt32(t)))
    var mu = INF
    var settled = 0
    while !hf.isEmpty && !hb.isEmpty {
        let kf = hf.topKey, kb = hb.topKey
        if kf + kb >= mu { break }
        if kf <= kb {
            let e = hf.pop(); let u = Int(e.node); let d = e.key
            if d > df[u] { continue }
            settled += 1
            for k in Int(fo[u])..<Int(fo[u + 1]) {
                let v = Int(ft[k]); let nd = d + UInt64(fw[k])
                if nd < df[v] {
                    if df[v] == INF { touched.append(UInt32(v)) }
                    df[v] = nd
                    hf.push(Entry(key: nd, node: UInt32(v)))
                }
                let ob = db[v]
                if ob != INF && nd + ob < mu { mu = nd + ob }
            }
        } else {
            let e = hb.pop(); let u = Int(e.node); let d = e.key
            if d > db[u] { continue }
            settled += 1
            for k in Int(ro[u])..<Int(ro[u + 1]) {
                let v = Int(rt[k]); let nd = d + UInt64(rw[k])
                if nd < db[v] {
                    if db[v] == INF { touched.append(UInt32(v)) }
                    db[v] = nd
                    hb.push(Entry(key: nd, node: UInt32(v)))
                }
                let of = df[v]
                if of != INF && nd + of < mu { mu = nd + of }
            }
        }
    }
    for v in touched { df[Int(v)] = INF; db[Int(v)] = INF }
    touched.removeAll(keepingCapacity: true)
    return (mu, settled)
}

var out = "idx,s,t,dist_ms,settled,query_ns\n"
let tq = now()
for i in 0..<min(nTrips, pairs.count) {
    let (s, t) = pairs[i]
    let q0 = now()
    let (d, st) = query(Int(s), Int(t), fo, ft, fw, ro, rt, rw, &df, &db, &hf, &hb, &touched)
    let q1 = now()
    out += "\(i),\(s),\(t),\(d),\(st),\(q1 - q0)\n"
}
let tqEnd = now()
try! out.write(toFile: args[3], atomically: true, encoding: .utf8)
print("swift done \(min(nTrips, pairs.count)) trips, query_wall_s=\(String(format: "%.3f", Double(tqEnd - tq) / 1e9))")
