import Foundation

// LB-088: sentence-shape rules around the model call (strategy "narrowlex"). Written from issue 254, trip_request.md,
// the dev set and new dev sentences; no gate or fresh sentence is used.
//   - avoid phrases ("skip the toll road", "no highways", "don't take 540", "tolls are fine") are removed before the
//     model sees the sentence and before the stop rules ground stops, so they can never become a stop
//   - "X on the way to Y", "X on my way home", "X and then home", "X, then take me to Y", "X before heading to Y":
//     Y is the destination and X a stop, when the model put the destination before the cue
//   - a destination correction ("Cary, no wait, Apex", "I mean", "scratch that") replaces the destination
//   - a qualifier said right after a place is kept ("RDU, uh, terminal 1", "the Costco in Durham")
//   - "a <Capitalized name>" not in the destination and not covered by a stop is a brand stop ("I need a Shell")

public enum PhraseRules {
    // MARK: avoid phrases

    static let road = #"(?:toll[\s-]*roads?|toll[\s-]*lanes?|tolls?|highways?|interstates?|freeways?|expressways?|turnpikes?|beltline|ferr(?:y|ies)|back\s+roads|main\s+roads|(?:i|interstate|highway|hwy|route|us|nc)[\s-]*\d{1,3}|\d{2,3})"#
    static let avoidPatterns: [String] = [
        // trigger + road (+ a short tail), up to the end of the clause or "and"
        #"\b(?:skip(?:ping)?|avoid(?:ing)?|no|without|stay(?:ing)?\s+off(?:\s+of)?|keep\s+off|stay\s+away\s+from|not\s+on|(?:i\s+)?(?:don'?t|do\s+not)\s+(?:want\s+to\s+)?(?:take|use|pay|go\s+on|drive\s+on|get\s+on|want)|let'?s\s+not\s+(?:take|use))\s+(?:the\s+|any\s+|for\s+)?"# + road
            + #"(?:\s+(?:roads?|please|today|if\s+(?:you\s+can|possible)|at\s+all))*\b"#,
        // "tolls are fine", "highways are okay"
        #"\b"# + road + #"\s+(?:are|is)\s+(?:fine|ok|okay|good|alright|all\s+right)\b"#,
    ]

    /// `text` without avoid phrases (the route options come from the settings UI, issue 115).
    public static func stripAvoid(_ text: String) -> String {
        var s = text
        for p in avoidPatterns {
            s = s.replacingOccurrences(of: p, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        guard s != text else { return text }
        s = s.replacingOccurrences(of: "\\s+([,.;!?])", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "([,;.])(\\s*[,;.])+", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\b(and|but)(\\s*[,;.]|\\s*$|\\s+(and|but)\\b)", with: "$2", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;")))
        s = s.replacingOccurrences(of: "^(and|but)\\b[\\s,]*", with: "", options: [.regularExpression, .caseInsensitive])
        return s
    }

    // MARK: words

    /// Normalized words of a sentence with the index of the spoken token each comes from.
    struct Words {
        let tokens: [String]          // raw tokens, split on spaces
        let w: [String]               // normalized words (StopRules.norm)
        let tok: [Int]                // token index of each normalized word
        init(_ text: String) {
            tokens = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
            var w: [String] = [], tok: [Int] = []
            for (i, t) in tokens.enumerated() { for n in StopRules.norm(t) { w.append(n); tok.append(i) } }
            self.w = w; self.tok = tok
        }
        func find(_ phrase: [String], from: Int = 0) -> Int? {
            guard !phrase.isEmpty, phrase.count <= w.count, from <= w.count - phrase.count else { return nil }
            for i in from...(w.count - phrase.count) where Array(w[i..<(i + phrase.count)]) == phrase { return i }
            return nil
        }
        func endsClause(_ t: Int) -> Bool { tokens[t].last.map { ",.;!?".contains($0) } ?? false }
    }

    static let fillers: Set<String> = ["uh", "um", "uhh", "umm", "like", "er", "erm", "so", "okay", "ok"]
    static let phraseStops: Set<String> = ["and", "but", "please", "thanks", "thank", "because", "cause", "then", "so", "real", "right", "now",
                                           "first", "too", "also", "near", "close", "around", "by", "with", "where", "since", "for", "on",
                                           "after", "before", "if", "i", "we", "it"]
    static let goVerbs: Set<String> = ["go", "head", "drive", "take", "get", "bring", "swing", "run", "pop", "continue", "carry"]

    /// The place phrase that starts at token `t`: leading fillers, articles and "my" dropped; it ends at a clause end
    /// or before a word like "and", "please", "then". Returns the raw words and the token range.
    static func phrase(_ W: Words, fromToken t0: Int) -> (String, Range<Int>)? {
        var t = t0
        while t < W.tokens.count {
            let n = StopRules.norm(W.tokens[t]).joined(separator: " ")
            let lowercaseThe = W.tokens[t].first.map { !$0.isUppercase } ?? true
            if fillers.contains(n) || ["a", "an", "my", "our"].contains(n) || (n == "the" && lowercaseThe) || n.isEmpty {
                if W.endsClause(t) && t > t0 { break }
                t += 1
            } else { break }
        }
        let start = t
        var parts: [String] = []
        while t < W.tokens.count {
            let n = StopRules.norm(W.tokens[t]).joined(separator: " ")
            if !parts.isEmpty && phraseStops.contains(n) { break }
            if parts.isEmpty && (phraseStops.contains(n) || fillers.contains(n)) { return nil }
            parts.append(W.tokens[t])
            if W.endsClause(t) { t += 1; break }
            t += 1
        }
        guard !parts.isEmpty else { return nil }
        let s = parts.joined(separator: " ").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.;!?\"")))
        guard !s.isEmpty, s.first.map({ !$0.isNumber }) ?? false else { return nil }
        return (s, start..<t)
    }

    /// Word index where `words` are said in `W`, if they are.
    static func position(_ W: Words, _ words: String) -> Int? {
        let n = StopRules.norm(words).filter { !["a", "an", "the", "my"].contains($0) }
        return W.find(n)
    }

    static func kindOf(_ words: String, like stops: [ModelStop], fallback: PlaceKind) -> ModelPlace {
        if let id = StopRules.category(for: words) { return ModelPlace(words: words, kind: .category, category: id) }
        let n = StopRules.norm(words)
        if let s = stops.first(where: { StopRules.norm($0.place.words).filter { !["a", "an", "the", "my"].contains($0) } == n }) {
            return ModelPlace(words: words, kind: s.place.kind, category: s.place.category)
        }
        return ModelPlace(words: words, kind: fallback, category: "fuel")
    }

    // MARK: destination

    static let wayCues: [[String]] = [
        "on the way to", "on my way to", "on our way to", "on the way over to", "on the way out to", "on the way down to",
        "on the way up to", "on the way back to", "along the way to", "en route to", "on the road to", "on the drive to",
        "before heading to", "before going to", "before i head to", "before i go to", "before we head to", "before we go to",
        "before heading over to", "before i get to", "before we get to",
    ].map { $0.split(separator: " ").map(String.init) }
    static let homeCues: [[String]] = [
        "on the way home", "on my way home", "on our way home", "on the way back home", "on my way back home", "before heading home",
        "before going home", "before i head home", "before we head home",
    ].map { $0.split(separator: " ").map(String.init) }
    static let correctionCues: [[String]] = ["no wait", "wait no", "i mean", "scratch that", "actually no", "sorry", "or rather", "make that", "change that to"]
        .map { $0.split(separator: " ").map(String.init) }

    /// Destination Y for "X <cue> Y": (word index of the cue, Y's words).
    static func wayTarget(_ W: Words) -> (Int, String)? {
        var best: (Int, String)?
        func consider(_ i: Int, _ y: String) { if best == nil || i < best!.0 { best = (i, y) } }
        for c in homeCues { if let i = W.find(c), i > 0 { consider(i, "home") } }
        for c in wayCues {
            if let i = W.find(c), i > 0, let (y, _) = phrase(W, fromToken: W.tok[i + c.count - 1] + 1) { consider(i, y) }
        }
        // "X (and) then home", "X, then take me to Y", "then over to Y"
        var from = 1
        while let i = W.find(["then"], from: from) {
            from = i + 1
            var j = i + 1
            while j < W.w.count, fillers.contains(W.w[j]) { j += 1 }
            guard j < W.w.count else { break }
            if ["home", "work"].contains(W.w[j]) || (W.w[j] == "back" && j + 1 < W.w.count && W.w[j + 1] == "home") {
                consider(i, W.w[j] == "back" ? "home" : W.w[j]); continue
            }
            var k = j
            if goVerbs.contains(W.w[k]) {
                k += 1
                while k < W.w.count, ["me", "us", "over", "on", "back", "out", "down", "up", "by"].contains(W.w[k]) { k += 1 }
                if k < W.w.count, ["home", "work"].contains(W.w[k]) { consider(i, W.w[k]); continue }
                guard k < W.w.count, W.w[k] == "to" else { continue }
                k += 1
            } else if W.w[k] == "to" || (W.w[k] == "over" && k + 1 < W.w.count && W.w[k + 1] == "to") {
                k += W.w[k] == "to" ? 1 : 2
            } else { continue }
            if k < W.w.count, let (y, _) = phrase(W, fromToken: W.tok[k]) { consider(i, y) }
        }
        return best
    }

    /// The destination and stops after the sentence-shape rules. `text` is what the model saw (times and avoid phrases removed).
    public static func fix(destination d: ModelPlace, stops: [ModelStop], text: String) -> (ModelPlace, [ModelStop]) {
        let W = Words(text)
        var dest = d, stops = stops
        let destAt = position(W, d.words)

        // a correction: the last cue followed by a place phrase replaces a destination said before it
        var corrected = false
        for c in correctionCues {
            guard let i = W.find(c), i > 0 else { continue }
            // the model already took the corrected place: the place said just before the cue is not a stop
            if let at = destAt, at >= i {
                stops.removeAll { s in
                    let n = StopRules.norm(s.place.words).filter { !["a", "an", "the", "my"].contains($0) }
                    guard let sp = W.find(n) else { return false }
                    return sp < i && sp + n.count >= i - 2
                }
                corrected = true
                break
            }
            guard let at = destAt, at < i else { continue }
            var t = W.tok[i + c.count - 1] + 1
            while t < W.tokens.count, ["go", "to", "take", "me", "head", "drive", "make", "it", "that"].contains(StopRules.norm(W.tokens[t]).joined()) { t += 1 }
            guard let (y, _) = phrase(W, fromToken: t), position(W, y).map({ $0 > i }) ?? false else { continue }
            let old = StopRules.norm(d.words)
            dest = kindOf(y, like: stops, fallback: d.kind == .brand ? .brand : .place)
            stops.removeAll { StopRules.norm($0.place.words) == old || StopRules.norm($0.place.words) == StopRules.norm(y) }
            corrected = true
            break
        }

        // "X on the way to Y", "X and then home"
        if !corrected, let (cue, y) = wayTarget(W) {
            let yAt = y == "home" || y == "work" ? nil : position(W, y)
            let destBefore = destAt.map { $0 < cue } ?? true
            let yNorm = StopRules.norm(y)
            if destBefore && StopRules.norm(d.words) != yNorm && (yAt == nil || yAt! > cue) {
                let old = d
                dest = kindOf(y, like: stops, fallback: .place)
                stops.removeAll { StopRules.norm($0.place.words).filter { !["a", "an", "the", "my"].contains($0) } == yNorm }
                // the old destination is a stop when it was said before the cue
                if let at = destAt, at < cue, !stops.contains(where: { StopRules.norm($0.place.words) == StopRules.norm(old.words) }) {
                    stops.insert(ModelStop(old, where_: .onTheWay), at: 0)
                }
            }
        }

        dest.words = qualified(W, dest.words)
        stops = stops.map { s in
            guard s.place.kind != .category else { return s }
            var s = s; s.place.words = qualified(W, s.place.words); return s
        }
        return (dest, stops)
    }

    static let qualifierHeads: Set<String> = ["terminal", "gate", "concourse", "building", "entrance", "door", "deck", "level", "lot",
                                              "exit", "suite", "wing", "tower", "hall", "section", "pavilion", "dock"]

    /// `words` with a qualifier said right after them kept: "terminal 2", "gate B", "in Cary", "on Hillsborough Street".
    static func qualified(_ W: Words, _ words: String) -> String {
        let n = StopRules.norm(words)
        guard !n.isEmpty, let at = W.find(n) else { return words }
        var t = W.tok[at + n.count - 1] + 1
        while t < W.tokens.count, fillers.contains(StopRules.norm(W.tokens[t]).joined()) { t += 1 }
        guard t < W.tokens.count else { return words }
        let first = StopRules.norm(W.tokens[t]).joined()
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.;!?\""))
        if qualifierHeads.contains(first), t + 1 < W.tokens.count, !W.endsClause(t) {
            let q = W.tokens[t].trimmingCharacters(in: trim) + " " + W.tokens[t + 1].trimmingCharacters(in: trim)
            return words.trimmingCharacters(in: trim) + " " + q
        }
        if ["in", "on", "off", "at"].contains(first), !W.endsClause(t) {
            var names: [String] = []
            var k = t + 1
            while k < W.tokens.count, let c = W.tokens[k].first, c.isUppercase, W.tokens[k] != "I" {
                names.append(W.tokens[k].trimmingCharacters(in: trim))
                if W.endsClause(k) { break }
                k += 1
            }
            if !names.isEmpty { return words.trimmingCharacters(in: trim) + " " + W.tokens[t] + " " + names.joined(separator: " ") }
        }
        return words
    }

    // MARK: brand stops

    /// Brand names said as "a <Capitalized name>" ("I need a Shell", "grab a Chick-fil-A") outside the destination
    /// that no stop covers, in spoken order.
    public static func brandStops(_ text: String, destinationWords: String, stops: [ModelStop]) -> [String] {
        let W = Words(text)
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.;!?\""))
        let destN = Set(StopRules.norm(destinationWords))
        let covered = Set(stops.flatMap { StopRules.norm($0.place.words) })
        var out: [String] = []
        var t = 1
        while t < W.tokens.count {
            let a = W.tokens[t - 1].lowercased()
            guard a == "a" || a == "an", W.tokens[t].first?.isUppercase == true, W.tokens[t] != "I" else { t += 1; continue }
            var names: [String] = []
            var k = t
            while k < W.tokens.count, let c = W.tokens[k].first, c.isUppercase, W.tokens[k] != "I" {
                names.append(W.tokens[k].trimmingCharacters(in: trim))
                if W.endsClause(k) { break }
                k += 1
            }
            let name = names.joined(separator: " ")
            let n = StopRules.norm(name)
            if !n.isEmpty, StopRules.category(for: name) == nil, destN.isDisjoint(with: n), covered.isDisjoint(with: n) { out.append(name) }
            t = k + 1
        }
        return out
    }
}
