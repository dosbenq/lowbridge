// Usage: swift run -c release search-bench INDEX.search.sqlite durham_queries.json|stop_queries.json|restaurant_queries.json [repeats]
// Prints a markdown table: expected vs actual top result and cold/warm latency per query.
import Foundation
import LowbridgeSearch

struct Suite: Decodable {
    /// durham_queries.json: `osm` is one id and `kind` is required. stop_queries.json (LB-062): `osm` is a list, any of
    /// which may be the first result, and all of them must be in the first `top` results. restaurant_queries.json (LB-079):
    /// each query names its `focus` (a key of `foci`), and passes when ANY of `osm` is in the first `top` results.
    struct Q: Decodable {
        var text: String; var kind: String?; var osm: [String]; var expect: String; var top: Int; var focus: String?
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            text = try c.decode(String.self, forKey: .text); kind = try c.decodeIfPresent(String.self, forKey: .kind)
            expect = try c.decode(String.self, forKey: .expect); top = try c.decodeIfPresent(Int.self, forKey: .top) ?? 1
            focus = try c.decodeIfPresent(String.self, forKey: .focus)
            if let many = try? c.decode([String].self, forKey: .osm) { osm = many } else { osm = [try c.decode(String.self, forKey: .osm)] }
        }
        enum K: String, CodingKey { case text, kind, osm, expect, top, focus }
    }
    var focus: Coordinate?; var foci: [String: Coordinate]?; var top: Int?; var limit: Int?; var queries: [Q]
}
let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: search-bench INDEX QUERIES.json [repeats]"); exit(2) }
// search-bench INDEX --eval CASES.jsonl OUT.jsonl [limit]: one search per line of CASES ({"id", "q", "focus": [lat, lon] or null}), with the
// app's limit of 6 unless given; writes {"id", "ms", "results"} per case. Scored by scripts/searchq/score_eval.py.
var isPack: ObjCBool = false
if a[1].hasPrefix("https://") || (FileManager.default.fileExists(atPath: a[1], isDirectory: &isPack) && isPack.boolValue) {   // the US set (USBench.swift)
    if a[2] == "--eval", a.count >= 5 { try await USBench.eval(a[1], cases: a[3], out: a[4], limit: a.count > 5 ? Int(a[5]) ?? 6 : 6); exit(0) }
    if a[2] == "--ask", a.count >= 5 { try await USBench.ask(a[1], a[3], Array(a[4...])); exit(0) }
    print("usage: search-bench PACK_DIR --eval CASES.jsonl OUT.jsonl [limit] | --ask LAT,LON QUERY..."); exit(2)
}
if a[2] == "--eval" {
    guard a.count >= 5 else { print("usage: search-bench INDEX --eval CASES.jsonl OUT.jsonl [limit]"); exit(2) }
    let limit = a.count > 5 ? Int(a[5]) ?? 6 : 6
    let index = try SearchIndex(path: a[1])
    _ = try index.search(SearchQuery(text: "warm up query", limit: 1))
    var out = Data()
    for line in try String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n") {
        let c = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        let f = (c["focus"] as? [Double]).map { Coordinate(lat: $0[0], lon: $0[1]) }
        let q = SearchQuery(text: c["q"] as! String, focus: f, limit: limit)
        let s = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)   // CPU time: steady on a busy machine
        var rec: [String: Any] = ["id": c["id"]!]
        do {
            let r = try index.search(q).results
            rec["ms"] = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - s) / 1e6
            rec["results"] = r.map { x -> [String: Any] in
                var d: [String: Any] = ["name": x.name, "context": x.context, "kind": x.kind.rawValue, "lat": x.location.lat, "lon": x.location.lon, "osm": x.osm]
                if let p = x.poi { d["poi"] = [p.amenity ?? "", p.shop ?? "", p.cuisine ?? "", p.brand ?? "", p.tourism ?? ""] }
                if let c = x.category { d["category"] = c }
                return d
            }
        } catch { rec["ms"] = 0.0; rec["results"] = [Any](); rec["error"] = "\(error)" }
        out += try JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys]) + Data("\n".utf8)
    }
    try out.write(to: URL(fileURLWithPath: a[4]))
    exit(0)
}
let repeats = a.count > 3 ? Int(a[3]) ?? 50 : 50
let suite = try JSONDecoder().decode(Suite.self, from: Data(contentsOf: URL(fileURLWithPath: a[2])))
let t0 = DispatchTime.now().uptimeNanoseconds
let index = try SearchIndex(path: a[1])
print("open index: \(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6) ms")
func pct(_ v: [Double], _ p: Double) -> Double { v.sorted()[min(v.count - 1, Int(p * Double(v.count)))] }

/// One expected id and a kind (durham): the first result must match. Several ids (stop): with top == 1 any of them may
/// be first; with top > 1 every one must appear among the first `top` results. Per-query focus (restaurant): any one of
/// them among the first `top` results.
func passes(_ q: Suite.Q, _ rs: [SearchResult]) -> Bool {
    if let k = q.kind { return rs.first?.osm == q.osm[0] && rs.first?.kind.rawValue == k }
    if q.focus != nil { return rs.prefix(suite.top ?? 5).contains { q.osm.contains($0.osm) } }
    let head = rs.prefix(q.top).map(\.osm)
    return q.top == 1 ? q.osm.contains(head.first ?? "") : q.osm.allSatisfy(head.contains)
}

print("| # | query | expected | top result | ok | cold ms | median ms | p95 ms | max ms |\n|---|---|---|---|---|---|---|---|---|")
var all: [Double] = [], passed = 0, empty = 0
for (i, q) in suite.queries.enumerated() {
    let query = SearchQuery(text: q.text, focus: q.focus.flatMap { suite.foci?[$0] } ?? suite.focus, limit: suite.limit)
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
    if results.isEmpty { empty += 1 }
    all += times
    let shown = top.map { t in "\(t.name), \(t.context) (\(t.osm), \(t.kind.rawValue)\(t.distanceM.map { String(format: ", %.1f km", $0 / 1000) } ?? ""))" } ?? "none"
    print("| \(i + 1) | `\(q.text)`\(q.focus.map { " @\($0)" } ?? "") | \(q.expect) (\(q.osm.joined(separator: "/"))) | \(shown) | \(ok ? "yes" : "NO") | "
          + String(format: "%.1f | %.1f | %.1f | %.1f |", cold, pct(times, 0.5), pct(times, 0.95), times.max()!))
    if !ok, ProcessInfo.processInfo.environment["SEARCH_BENCH_SHOW"] != nil {   // LB-084: the whole list of a failing query
        for t in results { print("|  |  |  | \(t.name), \(t.context) (\(t.osm), \(t.source)\(t.distanceM.map { String(format: ", %.1f km", $0 / 1000) } ?? "")) |  |") }
    }
}
print("\n\(passed)/\(suite.queries.count) correct (\(String(format: "%.1f", 100 * Double(passed) / Double(suite.queries.count)))%), \(empty) with no results; "
      + "warm runs: \(all.count), median \(String(format: "%.1f", pct(all, 0.5))) ms, p95 \(String(format: "%.1f", pct(all, 0.95))) ms, max \(String(format: "%.1f", all.max()!)) ms")
