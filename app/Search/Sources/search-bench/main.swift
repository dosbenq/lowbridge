// Usage: swift run -c release search-bench INDEX.search.sqlite durham_queries.json|stop_queries.json [repeats]
// Prints a markdown table: expected vs actual top result and cold/warm latency per query.
import Foundation
import LowbridgeSearch

struct Suite: Decodable {
    /// durham_queries.json: `osm` is one id and `kind` is required. stop_queries.json (LB-062): `osm` is a list, any of
    /// which may be the first result, and all of them must be in the first `top` results.
    struct Q: Decodable {
        var text: String; var kind: String?; var osm: [String]; var expect: String; var top: Int
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            text = try c.decode(String.self, forKey: .text); kind = try c.decodeIfPresent(String.self, forKey: .kind)
            expect = try c.decode(String.self, forKey: .expect); top = try c.decodeIfPresent(Int.self, forKey: .top) ?? 1
            if let many = try? c.decode([String].self, forKey: .osm) { osm = many } else { osm = [try c.decode(String.self, forKey: .osm)] }
        }
        enum K: String, CodingKey { case text, kind, osm, expect, top }
    }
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

/// One expected id and a kind (durham): the first result must match. Several ids (stop): with top == 1 any of them may
/// be first; with top > 1 every one must appear among the first `top` results.
func passes(_ q: Suite.Q, _ rs: [SearchResult]) -> Bool {
    if let k = q.kind { return rs.first?.osm == q.osm[0] && rs.first?.kind.rawValue == k }
    let head = rs.prefix(q.top).map(\.osm)
    return q.top == 1 ? q.osm.contains(head.first ?? "") : q.osm.allSatisfy(head.contains)
}

print("| # | query | expected | top result | ok | cold ms | median ms | p95 ms | max ms |\n|---|---|---|---|---|---|---|---|---|")
var all: [Double] = [], passed = 0
for (i, q) in suite.queries.enumerated() {
    let query = SearchQuery(text: q.text, focus: suite.focus)
    var times: [Double] = []
    var top: SearchResult?
    var results: [SearchResult] = []
    for _ in 0..<(repeats + 1) {
        let s = DispatchTime.now().uptimeNanoseconds
        let r = try index.search(query)
        times.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6)
        top = r.results.first; results = r.results
    }
    let cold = times.removeFirst()
    let ok = passes(q, results)
    if ok { passed += 1 }
    all += times
    print("| \(i + 1) | `\(q.text)` | \(q.expect) (\(q.osm.joined(separator: "/"))) | \(top.map { "\($0.name), \($0.context) (\($0.osm), \($0.kind.rawValue))" } ?? "none") | \(ok ? "yes" : "NO") | "
          + String(format: "%.1f | %.1f | %.1f | %.1f |", cold, pct(times, 0.5), pct(times, 0.95), times.max()!))
}
print("\n\(passed)/\(suite.queries.count) correct; warm runs: \(all.count), median \(String(format: "%.1f", pct(all, 0.5))) ms, p95 \(String(format: "%.1f", pct(all, 0.95))) ms, max \(String(format: "%.1f", all.max()!)) ms")
