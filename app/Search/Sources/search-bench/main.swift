// Usage: swift run -c release search-bench INDEX.search.sqlite durham_queries.json [repeats]
// Prints a markdown table: expected vs actual top result and cold/warm latency per query.
import Foundation
import LowbridgeSearch

struct Suite: Codable {
    struct Q: Codable { var text: String; var kind: String; var osm: String; var expect: String }
    var focus: Coordinate; var queries: [Q]
}
let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: search-bench INDEX QUERIES.json [repeats]"); exit(2) }
let repeats = a.count > 3 ? Int(a[3]) ?? 50 : 50
let suite = try JSONDecoder().decode(Suite.self, from: Data(contentsOf: URL(fileURLWithPath: a[2])))
let t0 = DispatchTime.now().uptimeNanoseconds
let index = try SearchIndex(path: a[1])
print("open index: \(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6) ms")
func pct(_ v: [Double], _ p: Double) -> Double { v.sorted()[min(v.count - 1, Int(p * Double(v.count)))] }

print("| # | query | expected | top result | ok | cold ms | median ms | p95 ms | max ms |\n|---|---|---|---|---|---|---|---|---|")
var all: [Double] = [], passed = 0
for (i, q) in suite.queries.enumerated() {
    let query = SearchQuery(text: q.text, focus: suite.focus)
    var times: [Double] = []
    var top: SearchResult?
    for _ in 0..<(repeats + 1) {
        let s = DispatchTime.now().uptimeNanoseconds
        let r = try index.search(query)
        times.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6)
        top = r.results.first
    }
    let cold = times.removeFirst()
    let ok = top?.osm == q.osm && top?.kind.rawValue == q.kind
    if ok { passed += 1 }
    all += times
    print("| \(i + 1) | `\(q.text)` | \(q.expect) (\(q.osm)) | \(top.map { "\($0.name), \($0.context) (\($0.osm), \($0.kind.rawValue))" } ?? "none") | \(ok ? "yes" : "NO") | "
          + String(format: "%.1f | %.1f | %.1f | %.1f |", cold, pct(times, 0.5), pct(times, 0.95), times.max()!))
}
print("\n\(passed)/\(suite.queries.count) correct; warm runs: \(all.count), median \(String(format: "%.1f", pct(all, 0.5))) ms, p95 \(String(format: "%.1f", pct(all, 0.95))) ms, max \(String(format: "%.1f", all.max()!)) ms")
