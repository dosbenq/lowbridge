// Learned path probabilities (LB-048): what the driver actually did at each junction, kept on the device only.
//
// Pure logic (Foundation only). A junction choice is keyed by OSM ids, so it survives a graph rebuild (edge and node
// ids do not):
//   context  "<osm node id>/<incoming way id>/<arrival sector>"   where the car arrives
//   choice   "<outgoing way id>/<departure sector>"               which way it left
// A sector is the edge's compass bearing at the node in 45 degree steps (0 = north, 1 = north-east, ...). The way ids
// alone cannot tell a left from a right turn onto a through road (both edges of that road carry the same way id), nor
// the two directions of an approach, so the sector is the direction part of the key. Counts only: no times, no
// positions, no trip sequences.
import Foundation
import LowbridgeEngine

/// One junction crossing: where the car arrived and which way it left.
public struct JunctionChoice: Equatable {
    public var context: String, choice: String
    public init(context: String, choice: String) { self.context = context; self.choice = choice }
}

/// Counts of the choices taken at each junction context. Each context keeps a total of at most `maxTotal`
/// (older choices fade as new ones arrive), and the store keeps at most `maxContexts` contexts (least recently
/// updated first out), so the file stays small.
public struct DrivingHistory: Codable, Equatable {
    /// Cap on the total count of one context. Counts are scaled down to it, so recent choices weigh more, and the
    /// weight of a branch never taken is at least k * rule / (k + maxTotal) (6% of its rule share for k = 2).
    public static let maxTotal = 30.0
    public static let maxContexts = 50_000
    static let dust = 0.05  // counts below this are dropped

    struct Context: Codable, Equatable { var t: Int; var n: [String: Double] }
    var version = 1
    var clock = 0
    var contexts: [String: Context] = [:]

    public init() {}
    public var isEmpty: Bool { contexts.isEmpty }
    public var contextCount: Int { contexts.count }

    /// Counts of the choices taken at `context`; nil when none.
    public func counts(context: String) -> [String: Double]? { contexts[context]?.n }

    public mutating func record(_ c: JunctionChoice) {
        clock += 1
        var x = contexts[c.context] ?? Context(t: 0, n: [:])
        x.t = clock
        x.n[c.choice, default: 0] += 1
        let total = x.n.values.reduce(0, +)
        if total > Self.maxTotal {
            let s = Self.maxTotal / total
            x.n = x.n.compactMapValues { $0 * s >= Self.dust ? $0 * s : nil }
        }
        contexts[c.context] = x
        if contexts.count > Self.maxContexts {
            for (k, _) in contexts.sorted(by: { $0.value.t < $1.value.t }).prefix(contexts.count - Self.maxContexts) { contexts[k] = nil }
        }
    }

    public mutating func clear() { self = DrivingHistory() }
}

/// Blend of the rule probabilities with the driver's counts: a Dirichlet prior built from the rules.
///
/// p_i = (k * r_i + n_i) / (k + N), over the branches with r_i > 0 (N is their total count). The prior is worth `k`
/// pseudo-visits spread as the rules say. If the driver always takes one branch, it overtakes the rules' favourite
/// once n > k * (r_favourite - r_taken). With k = 2, a turn the rules give 0.10 against a favourite at 0.80 reaches
/// 0.55 against 0.40 on the 2nd visit; after one visit it is still 0.40 against 0.53. Branches the rules rule out
/// (banned, closed, already on the path) stay at 0, and the result sums to 1 whenever the rules do. With no counts
/// the rules are returned untouched, bit for bit.
public enum PathBlend {
    public static let k = 2.0
    public static func blend(rule: [Double], counts: [Double], k: Double = PathBlend.k) -> [Double] {
        let n = rule.indices.map { rule[$0] > 0 ? max(counts[$0], 0) : 0 }, total = n.reduce(0, +)
        guard total > 0 else { return rule }
        return rule.indices.map { rule[$0] > 0 ? (k * rule[$0] + n[$0]) / (k + total) : 0 }
    }
}

extension Graph {
    /// Compass sector (0 = north, 45 degree steps clockwise) of a bearing in degrees.
    static func historySector(_ deg: Double) -> Int { Int(((deg + 22.5).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 45) }

    /// Context of arriving over edge a; nil when the graph has no OSM node ids.
    public func historyContext(_ a: Int) -> String? {
        nodeOsmId(target(a)).map { "\($0)/\(wayId(a))/\(Self.historySector(bearing(shape(a), end: true)))" }
    }
    /// Choice of leaving over edge b.
    public func historyChoice(_ b: Int) -> String { "\(wayId(b))/\(Self.historySector(bearing(shape(b), end: false)))" }
    /// The crossing a -> b, when b leaves the end of a and the node is a junction (two ways forward besides the U-turn).
    public func junctionChoice(from a: Int, to b: Int) -> JunctionChoice? {
        let tw = twin(a)
        guard source(b) == target(a), b != tw, outEdges(target(a)).filter({ $0 != tw }).count >= 2, let c = historyContext(a) else { return nil }
        return JunctionChoice(context: c, choice: historyChoice(b))
    }
}

/// Turns the matched edge of each fix into junction choices. A short edge skipped between two fixes is bridged when
/// exactly one edge joins the two; any other jump (a tunnel, a lost match) records nothing.
public struct JunctionRecorder {
    public private(set) var last: Int?
    private weak var graph: Graph?  // edge ids mean nothing on another graph (a new join of cells); weak, so it is not kept alive
    public init() {}
    public mutating func reset() { last = nil; graph = nil }

    /// Feed the matched edge of each fix (nil: no match). Returns the choices to record.
    public mutating func observe(edge: Int?, graph g: Graph) -> [JunctionChoice] {
        if g !== graph { last = nil; graph = g }
        guard let e = edge, e >= 0, e < g.edgeCount else { last = nil; return [] }
        defer { last = e }
        guard let a = last, a != e else { return [] }
        if g.source(e) == g.target(a) { return g.junctionChoice(from: a, to: e).map { [$0] } ?? [] }
        let tw = g.twin(a), via = g.outEdges(g.target(a)).filter { $0 != tw && g.target($0) == g.source(e) }
        guard via.count == 1, via[0] != e else { return [] }
        return [g.junctionChoice(from: a, to: via[0]), g.junctionChoice(from: via[0], to: e)].compactMap { $0 }
    }
}

/// The history as one JSON file, on this device only (no network, no iCloud), like `PlacesFile`.
public struct DrivingHistoryFile {
    public let url: URL
    public init(url: URL) { self.url = url }

    /// Empty history when the file is missing, unreadable or of another version.
    public func load() -> DrivingHistory {
        guard let h = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(DrivingHistory.self, from: $0) }), h.version == 1 else { return DrivingHistory() }
        return h
    }

    /// Writes the file and marks it excluded from iCloud and computer backups. The flag is set after every write
    /// because an atomic write replaces the file and a new file starts without it.
    @discardableResult
    public func save(_ h: DrivingHistory) -> Bool {
        guard (try? JSONEncoder().encode(h).write(to: url, options: .atomic)) != nil else { return false }
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        var u = url
        try? u.setResourceValues(v)
        return true
    }

    /// Deletes the file.
    public func remove() { try? FileManager.default.removeItem(at: url) }
}

/// The history plus its file. Choices are kept in memory and written by `flush()` (when guidance ends or the app goes
/// to the background), not at every junction. `clear()` empties the memory and deletes the file.
public struct DrivingHistoryStorage {
    public private(set) var history: DrivingHistory
    private let file: DrivingHistoryFile
    private var dirty = false

    public init(file: DrivingHistoryFile) { self.file = file; history = file.load() }

    public mutating func record(_ cs: [JunctionChoice]) {
        for c in cs { history.record(c) }
        dirty = dirty || !cs.isEmpty
    }
    public mutating func flush() { if dirty { file.save(history); dirty = false } }
    public mutating func clear() { history.clear(); dirty = false; file.remove() }
}
