// Horizon store: rebuilds the provider's state from its messages (horizon.md "Messages", "Snapshot"). The only
// thing UI code reads. Path probabilities are derived here: after a `path`, an `update` or a trim that re-roots
// the main path, the store recomputes them for the whole subtree below.

public struct HorizonStore {
    public enum StoreError: Error, Equatable { case seqGap(expected: UInt64, got: UInt64), unknownPath(UInt32), badJunction(UInt32, Double), badProfile(String) }

    public private(set) var epoch: UInt32 = 0, seq: UInt64 = 0
    public private(set) var meta: HorizonMeta?
    public private(set) var position: HorizonPosition?
    public private(set) var paths: [UInt32: HorizonPath] = [:]

    public init() {}

    public var mainPath: HorizonPath? { position.flatMap { paths[$0.path_id] } }

    /// Apply one message. Throws on a `seq` gap (ask the provider to resync) or an unknown path id.
    public mutating func apply(_ m: HorizonMessage) throws {
        if m.epoch < epoch { return }  // older epoch: ignored
        let resync: Bool
        if case .reset = m.body { resync = m.epoch > epoch } else { resync = false }  // a newer reset recovers from a gap
        if seq != 0 && m.seq != seq + 1 && !resync { throw StoreError.seqGap(expected: seq + 1, got: m.seq) }
        seq = m.seq; epoch = m.epoch
        switch m.body {
        case .reset:
            paths = [:]; position = nil
        case .meta(let x):
            meta = x
        case .path(let p):
            if let q = p.parent_id, paths[q] == nil { throw StoreError.unknownPath(q) }
            paths[p.id] = p
            recompute(p.id)
        case .extend(let x):
            guard var p = paths[x.path_id] else { throw StoreError.unknownPath(x.path_id) }
            p.end_m = x.end_m; p.end = x.end
            p.edges += x.edges; p.junctions += x.junctions
            p.profiles.append(x.profiles)
            paths[x.path_id] = p
        case .update(let u):
            guard var p = paths[u.path_id] else { throw StoreError.unknownPath(u.path_id) }
            if let off = u.junction_offset_m, let br = u.branches {
                guard let k = p.junctions.firstIndex(where: { abs($0.offset_m - off) < 0.05 }) else { throw StoreError.badJunction(u.path_id, off) }
                p.junctions[k].branches = br
                paths[u.path_id] = p
                for c in children(u.path_id) { recompute(c) }  // a branch probability changed: walk the subtree
            } else if u.profile == "speed_limit", let from = u.from_m, let to = u.to_m, let spots = u.spots, p.profiles.speed_limit != nil {
                p.profiles.speed_limit!.spots.removeAll { dm($0.at_m) >= dm(from) && dm($0.at_m) < dm(to) }
                p.profiles.speed_limit!.spots = (p.profiles.speed_limit!.spots + spots).sorted { $0.at_m < $1.at_m }
                paths[u.path_id] = p
            } else { throw StoreError.badProfile(u.profile ?? "") }
        case .position(let x):
            guard paths[x.path_id] != nil else { throw StoreError.unknownPath(x.path_id) }
            position = x
        case .branchSwitch(let x):
            guard paths[x.from_path_id] != nil else { throw StoreError.unknownPath(x.from_path_id) }
            guard paths[x.to_path_id] != nil else { throw StoreError.unknownPath(x.to_path_id) }
        case .trim(let t):
            for c in t.cuts {
                guard var p = paths[c.path_id] else { throw StoreError.unknownPath(c.path_id) }
                p.start_m = max(p.start_m, c.start_m)
                let cut = dm(p.start_m)  // compared in decimetres (offsets have 0.1 m precision)
                p.edges.removeAll { dm($0.start_m + $0.length_m) <= cut }
                p.junctions.removeAll { dm($0.offset_m) < cut }
                p.profiles.trim(cut)  // a step profile keeps its last spot before the new start
                paths[c.path_id] = p
            }
            let main = position?.path_id
            for r in t.removed {  // a removed path goes with its subtree, except the main path's own line below it
                guard paths[r] != nil else { throw StoreError.unknownPath(r) }
                var gone = descendants(r).union([r])
                if let mid = main, gone.contains(mid) { gone.subtract(descendants(mid).union([mid])) }
                for d in gone { paths[d] = nil }
            }
            if let mid = main, let q = paths[mid]?.parent_id, paths[q] == nil {  // the main path becomes a root
                paths[mid]!.parent_id = nil; paths[mid]!.parent_offset_m = nil
                recompute(mid)
            }
        }
    }

    func dm(_ x: Double) -> Int { Int((x * 10).rounded()) }
    func children(_ id: UInt32) -> [UInt32] { paths.values.filter { $0.parent_id == id }.map(\.id).sorted() }
    func descendants(_ id: UInt32) -> Set<UInt32> {
        var out = Set<UInt32>(), stack = [id]
        while let x = stack.popLast() { for c in children(x) where out.insert(c).inserted { stack.append(c) } }
        return out
    }

    /// Path probability = parent's probability x the branch probability of this path at its junction; 1 for a root.
    /// Recomputed for the path and every descendant.
    mutating func recompute(_ id: UInt32) {
        guard let p = paths[id] else { return }
        if let q = p.parent_id, let parent = paths[q], let off = p.parent_offset_m {
            let j = parent.junctions.first { abs($0.offset_m - off) < 0.05 }
            if let b = j?.branches.first(where: { $0.path_id == id }) { paths[id]!.probability = parent.probability * b.probability }
        } else {
            paths[id]!.probability = 1
        }
        for c in children(id) { recompute(c) }
    }

    /// Full state: paths parents first (roots by id, then children by id).
    public var snapshot: HorizonSnapshot {
        var order: [HorizonPath] = []
        var queue = paths.values.filter { $0.parent_id == nil }.map(\.id).sorted()
        while !queue.isEmpty {
            let id = queue.removeFirst()
            order.append(paths[id]!); queue += children(id)
        }
        return HorizonSnapshot(epoch: epoch, seq: seq, meta: meta, position: position, paths: order)
    }

    /// Breaches of the spec's invariants (horizon.md "Model"), for tests and replay checks: contiguous edges, branches
    /// summing to 1 with one continuation that is this path and (off the route) the most probable, banned branches
    /// at 0 with no path, a child's probability = parent's x its branch, and no edge twice on a path.
    public func invariantViolations() -> [String] {
        var bad: [String] = []
        for p in paths.values {
            var at = p.edges.first.map { dm($0.start_m) } ?? dm(p.start_m)
            for e in p.edges {
                if dm(e.start_m) != at { bad.append("path \(p.id): gap at \(e.start_m)"); at = dm(e.start_m) }
                at += dm(e.length_m)
            }
            if at != dm(p.end_m) { bad.append("path \(p.id): edges end at \(Double(at) / 10), end_m \(p.end_m)") }
            if Set(p.edges.map(\.edge)).count != p.edges.count { bad.append("path \(p.id): repeats an edge") }
            for j in p.junctions {
                let c = j.branches.filter(\.continuation)
                if abs(j.branches.reduce(0) { $0 + $1.probability } - 1) > 1e-6 { bad.append("path \(p.id) @\(j.offset_m): sum") }
                if c.count != 1 || c[0].path_id != p.id { bad.append("path \(p.id) @\(j.offset_m): continuation") }
                else if !p.on_route && j.branches.contains(where: { $0.probability > c[0].probability }) { bad.append("path \(p.id) @\(j.offset_m): not argmax") }
                if j.branches.contains(where: { !$0.allowed && ($0.probability != 0 || $0.path_id != nil) }) { bad.append("path \(p.id) @\(j.offset_m): banned branch") }
            }
            if let q = p.parent_id, let parent = paths[q] {
                let b = parent.junctions.first { abs($0.offset_m - (p.parent_offset_m ?? -1)) < 0.05 }?.branches.first { $0.path_id == p.id }
                if let b, abs(p.probability - parent.probability * b.probability) > 1e-9 { bad.append("path \(p.id): probability") }
            } else if p.parent_id == nil && p.probability != 1 { bad.append("path \(p.id): root probability") }
        }
        return bad
    }

    /// The next junction ahead of the car on the main path, within d_m.
    public func nextJunction(within d_m: Double) -> (distance_m: Double, junction: HorizonJunction)? {
        guard let pos = position, let p = mainPath,
              let j = p.junctions.first(where: { $0.offset_m > pos.offset_m && $0.offset_m - pos.offset_m <= d_m }) else { return nil }
        return (j.offset_m - pos.offset_m, j)
    }
}
