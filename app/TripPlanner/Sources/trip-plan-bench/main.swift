// Opt-in NC run of the trip solver over tests/voice/requests.jsonl (LB-064), with timings.
//
//   swift build -c release && .build/release/trip-plan-bench <graph> <search.sqlite> <requests.jsonl> <out-dir> [runs=3]
//
// Each case's expected TripRequest is solved (an edit case: its expected TripEdit applied to its context, checked against
// expected_result first). Clock: 2026-12-15 07:00 America/New_York; current location downtown Durham; "home" is a saved place (the test Home is Duke Chapel, a public landmark).
// Writes <out-dir>/plans.jsonl (one plan per case) and prints a Markdown table.
import Foundation
import LowbridgeEngine
import LowbridgeSearch
import LowbridgeTripPlanner

let a = CommandLine.arguments
guard a.count >= 5 else { print("usage: trip-plan-bench <graph> <search.sqlite> <requests.jsonl> <out-dir> [runs]"); exit(2) }
let runs = a.count > 5 ? Int(a[5])! : 3
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
var t = now()
let engine = try Engine(graphPath: a[1]); engine.prepare()
let loadMs = Double(now() - t) / 1e6
let index = try SearchIndex(path: a[2])
let solver = TripSolver(engine: engine, index: index)
let tz = TimeZone(identifier: "America/New_York")!
let clock = ISO8601DateFormatter().date(from: "2026-12-15T07:00:00-05:00")!
let ctx = SolveContext(now: clock, timeZone: tz, currentLocation: EngineCoordinate(lat: 35.9940, lon: -78.8986),
                       savedPlaces: ["home": SavedPlace(name: "Home", lat: 36.0016611, lon: -78.9399897)])

struct Case: Decodable {
    var id: String, tags: [String], text: String
    var context: TripRequest?
    var expected: AnyJSON
    var expected_result: TripRequest?
}
struct AnyJSON: Decodable { let data: Data
    init(from d: Decoder) throws {
        let v = try d.singleValueContainer().decode(JSONValue.self); data = try JSONEncoder().encode(v)
    }
}
indirect enum JSONValue: Codable {
    case s(String), n(Double), b(Bool), o([String: JSONValue]), a([JSONValue]), null
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null } else if let x = try? c.decode(Bool.self) { self = .b(x) } else if let x = try? c.decode(Double.self) { self = .n(x) }
        else if let x = try? c.decode(String.self) { self = .s(x) } else if let x = try? c.decode([String: JSONValue].self) { self = .o(x) } else { self = .a(try c.decode([JSONValue].self)) }
    }
    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self { case .s(let x): try c.encode(x); case .n(let x): try c.encode(x); case .b(let x): try c.encode(x)
        case .o(let x): try c.encode(x); case .a(let x): try c.encode(x); case .null: try c.encodeNil() }
    }
}

let lines = try String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n")
let cases = try lines.map { try JSONDecoder().decode(Case.self, from: Data($0.utf8)) }
try FileManager.default.createDirectory(atPath: a[4], withIntermediateDirectories: true)
let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
var out = ""
print("graph + snap index \(Int(loadMs)) ms; \(cases.count) cases, \(runs) timed runs each after one warm-up; release build on the Mac (not the phone)\n")
print("| case | tags | status | from -> to (matched) | stops in order | drive / total min | arrive | deadline | conflicts | routes | median ms | max ms |")
print("|---|---|---|---|---|---|---|---|---|---|---|---|")
var medians: [Double] = []
for c in cases {
    var req: TripRequest
    var editNote = ""
    if let prev = c.context {
        let e = try JSONDecoder().decode(TripEdit.self, from: c.expected.data)
        req = try prev.apply(e)
        if let er = c.expected_result { editNote = req == er.canonical ? " (edit ok)" : " (EDIT MISMATCH)" }
    } else {
        req = try JSONDecoder().decode(TripRequest.self, from: c.expected.data)
    }
    var plan = try solver.solve(req, context: ctx)
    var times: [Double] = []
    for _ in 0..<runs { plan = try solver.solve(req, context: ctx); times.append(plan.timing.total_ms) }
    times.sort()
    let med = times[times.count / 2]
    medians.append(med)
    out += String(data: try enc.encode(["id": c.id]), encoding: .utf8)!.dropLast() + ",\"plan\":" + String(data: try enc.encode(plan), encoding: .utf8)! + "}\n"
    func m(_ p: ResolvedPlace?) -> String { guard let p else { return "-" }; return p.query == "current location" ? "here" : "\(p.query) → \(p.name)" }
    let stops = plan.stops.map { "\($0.place.query) → \($0.place.name)\($0.detour_min.map { " (+\($0) min)" } ?? "")" }.joined(separator: "; ")
    let total = plan.total.map { "\(Int(($0.duration_s / 60).rounded())) / \($0.minutes)" } ?? "-"
    let dl = plan.deadline.map { "\($0.arrive_by) \($0.status.rawValue) (\($0.spare_min))" } ?? (plan.fuel.map { "fuel \($0.status.rawValue)" } ?? "")
    let fuel = plan.fuel.map { $0.status != .not_needed && plan.deadline != nil ? "; fuel \($0.status.rawValue)" : "" } ?? ""
    let conf = plan.conflicts.map { "\($0.code.rawValue)" + ($0.options.isEmpty ? "" : " [" + $0.options.map(\.code.rawValue).joined(separator: ", ") + "]") }.joined(separator: "; ")
    print("| \(c.id)\(editNote) | \(c.tags.joined(separator: " ")) | \(plan.status.rawValue) | \(m(plan.origin)) / \(m(plan.destination)) | \(stops) | \(total) | \(plan.arrive ?? "-") | \(dl)\(fuel) | \(conf) | \(plan.timing.routes) | \(String(format: "%.0f", med)) | \(String(format: "%.0f", times.last!)) |")
}
try out.write(toFile: a[4] + "/plans.jsonl", atomically: true, encoding: .utf8)
medians.sort()
print(String(format: "\nper-case median solve time: median %.0f ms, p90 %.0f ms, max %.0f ms", medians[medians.count / 2], medians[Int(Double(medians.count) * 0.9)], medians.last!))
