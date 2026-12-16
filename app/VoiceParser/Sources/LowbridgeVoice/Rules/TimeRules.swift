import Foundation

// LB-080: explicit spoken times by deterministic rules (no model). Scope (issue 115, 2026-12-15): a time is set
// only when the driver says one ("arrive by 7:30 for a show", "leave at 6 pm", "in 20 minutes"); otherwise none.
//
// A clock time counts only after a trigger word: "by", "at", "before" (arrive or depart by the words before it in
// the same clause), or a correction ("no wait", "actually make that", "make it", "I mean") that replaces the time
// said just before it. A relative time is "in N minutes / hours" (also "half an hour", "an hour"). Numbers that are
// not times (miles, feet, "terminal 2", "at 5 Points") are not taken.
//
// AM or PM without the wall clock (so results do not depend on when the code runs), first rule that applies:
//   1. said: "8 PM", "7:30pm", "a.m."; 24-hour "18:30"; noon, midnight
//   2. a part of day said with the time or once in the sentence: tonight, this evening, in the afternoon -> PM;
//      in the morning, this morning -> AM
//   3. another time in the same sentence with AM or PM said ("leave at 8 AM ... by 9:30" -> 9:30 AM)
//   4. an evening event is named (show, movie, concert, game, dinner, play) -> PM
//   5. otherwise 12 is noon, 1 to 6 is PM, 7 to 11 is AM.

public struct SpokenTimes: Equatable, Sendable {
    public var arriveBy: String?
    public var departAt: String?
    public var arriveInMin: Int?
    public var departInMin: Int?

    public init(arriveBy: String? = nil, departAt: String? = nil, arriveInMin: Int? = nil, departInMin: Int? = nil) {
        self.arriveBy = arriveBy; self.departAt = departAt; self.arriveInMin = arriveInMin; self.departInMin = departInMin
    }

    /// trip_request.md keys for the times that were said.
    public var json: [String: Any] {
        var d: [String: Any] = [:]
        if let v = arriveBy { d["arrive_by"] = v }
        if let v = departAt { d["depart_at"] = v }
        if let v = arriveInMin { d["arrive_in_min"] = v }
        if let v = departInMin { d["depart_in_min"] = v }
        return d
    }
}

public enum TimeRules {
    struct Token {
        let raw: String        // as written, without surrounding punctuation
        let word: String       // lowercased, without surrounding punctuation
        let range: NSRange     // of the whole token in the text
        let commaAfter: Bool   // the token ends a clause (, . ; ! ?)
    }

    enum Meridiem { case am, pm }
    enum Role { case arrive, depart }

    struct Clock {
        var hour: Int, minute: Int
        var meridiem: Meridiem?
        var dayPart: Meridiem?
        var is24h: Bool
    }

    struct Found {
        var role: Role
        var clock: Clock?
        var minutes: Int?
        var range: NSRange       // trigger through the last token of the time
        var correction: Bool
    }

    static let fillers: Set<String> = ["um", "uh", "er", "erm", "like", "hmm"]
    static let departCues: Set<String> = ["leave", "leaving", "depart", "departing", "head", "heading", "start", "starting", "set", "setting", "go", "going"]
    static let departCuePairs: [(String, String)] = [("head", "out"), ("heading", "out"), ("set", "off"), ("setting", "off"),
                                                     ("get", "going"), ("go", "at"), ("going", "at"), ("start", "at"), ("starting", "at")]
    static let arriveCues: Set<String> = ["be", "arrive", "arriving", "get", "reach", "there", "make"]
    static let eveningEvents: Set<String> = ["show", "movie", "concert", "game", "dinner", "play", "gig", "musical", "theater", "theatre"]
    static let units: Set<String> = ["mile", "miles", "mi", "foot", "feet", "ft", "pound", "pounds", "lb", "lbs", "percent", "minutes",
                                     "minute", "mins", "min", "hours", "hour", "tons", "ton", "exit", "exits", "lanes", "people", "stops"]
    static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "forty-five": 45, "fifty": 50,
        "sixty": 60, "ninety": 90, "a": 1, "an": 1,
    ]
    static let minuteWords: [String: Int] = ["fifteen": 15, "thirty": 30, "forty-five": 45, "o'clock": 0, "oclock": 0]

    static func tokenize(_ text: String) -> [Token] {
        let ns = text as NSString
        var out: [Token] = []
        let re = try! NSRegularExpression(pattern: "\\S+")
        let trim = CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "'.:-"))
            .union(CharacterSet(charactersIn: "\"“”‘’"))
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let s = ns.substring(with: m.range)
            let comma = s.last.map { ",.;!?".contains($0) } ?? false
            var raw = s.trimmingCharacters(in: trim)
            // a trailing period is punctuation unless the token is "a.m." / "p.m."
            while raw.hasSuffix(".") && !["a.m.", "p.m."].contains(raw.lowercased()) { raw.removeLast() }
            while raw.hasSuffix(":") || raw.hasSuffix("-") { raw.removeLast() }
            out.append(Token(raw: raw, word: raw.lowercased(), range: m.range, commaAfter: comma))
        }
        return out
    }

    static func meridiem(_ w: String) -> Meridiem? {
        switch w {
        case "am", "a.m.", "a.m": return .am
        case "pm", "p.m.", "p.m": return .pm
        default: return nil
        }
    }

    /// A part of day starting at token `i`: (AM/PM, tokens used).
    static func dayPart(_ t: [Token], _ i: Int) -> (Meridiem, Int)? {
        func w(_ k: Int) -> String { k < t.count ? t[k].word : "" }
        let parts: [String: Meridiem] = ["morning": .am, "afternoon": .pm, "evening": .pm, "night": .pm]
        if w(i) == "tonight" { return (.pm, 1) }
        if w(i) == "this" || w(i) == "tomorrow", let m = parts[w(i + 1)] { return (m, 2) }
        if w(i) == "in" && w(i + 1) == "the", let m = parts[w(i + 2)] { return (m, 3) }
        if w(i) == "at" && w(i + 1) == "night" { return (.pm, 2) }
        return nil
    }

    static func skipFillers(_ t: [Token], _ i: Int) -> Int {
        var j = i
        while j < t.count && fillers.contains(t[j].word) { j += 1 }
        return j
    }

    /// A clock time at token `i`: the clock and the index after it.
    static func clock(_ t: [Token], _ i: Int) -> (Clock, Int)? {
        guard i < t.count else { return nil }
        var w = t[i].word
        var c: Clock
        var j = i + 1
        var attached: Meridiem?
        for (suffix, m) in [("a.m.", Meridiem.am), ("p.m.", .pm), ("am", .am), ("pm", .pm)] where w.count > suffix.count && w.hasSuffix(suffix) {
            let head = String(w.dropLast(suffix.count))
            if head.allSatisfy({ $0.isNumber || $0 == ":" }) { w = head; attached = m; break }
        }
        if w == "noon" { return (Clock(hour: 12, minute: 0, meridiem: .pm, dayPart: nil, is24h: false), j) }
        if w == "midnight" { return (Clock(hour: 0, minute: 0, meridiem: .am, dayPart: nil, is24h: true), j) }
        if let m = w.wholeMatch(of: #/(\d{1,2})(?::(\d{2}))?/#) {
            let h = Int(m.1)!, mi = m.2.map { Int($0)! } ?? 0
            guard h <= 23, mi <= 59 else { return nil }
            c = Clock(hour: h, minute: mi, meridiem: attached, dayPart: nil, is24h: h == 0 || h > 12)
        } else if let h = numberWords[w], h <= 12, w != "a", w != "an" {
            c = Clock(hour: h, minute: 0, meridiem: nil, dayPart: nil, is24h: false)
            if j < t.count, let mi = minuteWords[t[j].word] { c.minute = mi; j += 1 }
        } else {
            return nil
        }
        if j < t.count, ["o'clock", "oclock"].contains(t[j].word) { j += 1 }
        if c.meridiem == nil, j < t.count, let m = meridiem(t[j].word) { c.meridiem = m; j += 1 }
        if c.meridiem == nil && !c.is24h, j < t.count, !t[j - 1].commaAfter {
            // "at 5 Points", "at 35 miles": a capitalized word or a unit right after the number means it is not a time
            let next = t[j]
            if units.contains(next.word) { return nil }
            if let f = next.raw.first, f.isUppercase, dayPart(t, j) == nil, meridiem(next.word) == nil { return nil }
        }
        if let (p, n) = dayPart(t, j) { c.dayPart = p; j += n }
        return (c, j)
    }

    /// "20 minutes", "an hour", "half an hour", "2 hours", "an hour and a half" at token `i`.
    static func duration(_ t: [Token], _ i: Int) -> (Int, Int)? {
        func w(_ k: Int) -> String { k < t.count ? t[k].word : "" }
        if w(i) == "half" && w(i + 1) == "an" && w(i + 2) == "hour" { return (30, i + 3) }
        if (w(i) == "a" && w(i + 1) == "half" && w(i + 2) == "hour") { return (30, i + 3) }
        var n: Int?
        if let v = Int(w(i)) { n = v } else if let v = numberWords[w(i)] { n = v }
        else if let m = w(i).wholeMatch(of: #/(\d+)-?min(?:ute)?s?/#) { return (Int(m.1)!, i + 1) }
        guard let n, n > 0 else { return nil }
        let unit = w(i + 1)
        if ["minutes", "minute", "mins", "min"].contains(unit) { return (n, i + 2) }
        if ["hours", "hour", "hrs", "hr"].contains(unit) {
            if w(i + 2) == "and" && w(i + 3) == "a" && w(i + 4) == "half" { return (n * 60 + 30, i + 5) }
            return (n * 60, i + 2)
        }
        return nil
    }

    /// Depart if a leave word comes before `i` in the same clause; arrive otherwise.
    static func role(_ t: [Token], before i: Int) -> Role {
        var k = i - 1
        while k >= 0 {
            if t[k].commaAfter && k < i - 1 { break }
            if ["and", "then", "but"].contains(t[k].word) { break }
            if ["leave", "leaving", "depart", "departing"].contains(t[k].word) { return .depart }
            if k + 1 < t.count, departCuePairs.contains(where: { $0 == (t[k].word, t[k + 1].word) }), k + 1 <= i {
                // "go at", "start at", "head out": only when the pair ends right at the trigger or is a full phrase
                if t[k + 1].word != "at" || k + 1 == i { return .depart }
            }
            k -= 1
        }
        return .arrive
    }

    static let correctionWords: Set<String> = ["wait", "actually", "sorry", "rather", "mean"]

    /// Times said in `text`, and the text with those time phrases removed (for the model).
    public static func extract(_ text: String) -> (times: SpokenTimes, rest: String) {
        let t = tokenize(text)
        var found: [Found] = []
        var i = 0
        while i < t.count {
            let w = t[i].word
            let prev = i > 0 ? t[i - 1].word : ""
            var isCorrection = correctionWords.contains(w) || (prev == "make" && (w == "that" || w == "it")) || (w == "say" && ["let's", "lets"].contains(prev))
            let isTrigger = ["by", "at", "before", "around"].contains(w) || isCorrection
            if w == "in" {
                let j = skipFillers(t, i + 1)
                if let (mins, end) = duration(t, j) {
                    let r = role(t, before: i)
                    found.append(Found(role: r, clock: nil, minutes: mins, range: span(t, i, end), correction: false))
                    i = end
                    continue
                }
            }
            if isTrigger {
                var j = skipFillers(t, i + 1)
                // "actually make that 5:45", "no wait, make it 7:30"
                if isCorrection && j + 1 < t.count && t[j].word == "make" && ["that", "it"].contains(t[j + 1].word) { j = skipFillers(t, j + 2) }
                if let (c, end) = clock(t, j) {
                    if isCorrection && found.isEmpty && !(prev == "make") { isCorrection = false }
                    let start = isCorrection && i > 0 && t[i - 1].word == "no" ? i - 1 : (prev == "make" ? i - 1 : i)
                    let r = isCorrection ? (found.last?.role ?? .arrive) : role(t, before: i)
                    if isCorrection || !(c.meridiem == nil && c.dayPart == nil && w == "at" && !isClockLike(t[j].word) && !looksLikeTimeContext(t, i)) {
                        found.append(Found(role: r, clock: c, minutes: nil, range: span(t, start, end), correction: isCorrection))
                        i = end
                        continue
                    }
                }
            }
            i += 1
        }
        // a correction replaces the time said just before it
        var kept: [Found] = []
        for f in found {
            if f.correction, let k = kept.lastIndex(where: { $0.role == f.role }) { kept.remove(at: k) }
            kept.append(f)
        }
        let sentenceDayPart: Meridiem? = {
            let parts = Set((0..<t.count).compactMap { dayPart(t, $0)?.0 })
            return parts.count == 1 ? parts.first : nil
        }()
        let saidMeridiem = kept.compactMap { $0.clock?.meridiem ?? $0.clock?.dayPart }.first
        let evening = t.contains { eveningEvents.contains($0.word) }
        var out = SpokenTimes()
        for f in kept {
            if let c = f.clock {
                let hhmm = resolve(c, sentence: sentenceDayPart, other: saidMeridiem, evening: evening)
                if f.role == .arrive { out.arriveBy = hhmm; out.arriveInMin = nil } else { out.departAt = hhmm; out.departInMin = nil }
            } else if let m = f.minutes, (1...1440).contains(m) {
                if f.role == .arrive { out.arriveInMin = m; out.arriveBy = nil } else { out.departInMin = m; out.departAt = nil }
            }
        }
        return (out, remove(text, found.map(\.range)))
    }

    /// "at 9" with nothing else is still a time when an arrive or leave word is in the clause ("be there at 9").
    static func looksLikeTimeContext(_ t: [Token], _ i: Int) -> Bool {
        var k = i - 1
        while k >= 0 && k >= i - 4 {
            if arriveCues.contains(t[k].word) || departCues.contains(t[k].word) { return true }
            if t[k].commaAfter && k < i - 1 { break }
            k -= 1
        }
        return false
    }

    static func isClockLike(_ w: String) -> Bool { w.contains(":") || w == "noon" || w == "midnight" || w.hasSuffix("am") || w.hasSuffix("pm") }

    static func resolve(_ c: Clock, sentence: Meridiem?, other: Meridiem?, evening: Bool) -> String {
        var h = c.hour
        if !c.is24h {
            let m: Meridiem = c.meridiem ?? c.dayPart ?? sentence ?? other ?? (evening ? .pm : ((1...6).contains(h) || h == 12 ? .pm : .am))
            h = h % 12 + (m == .pm ? 12 : 0)
        }
        return String(format: "%02d:%02d", h, c.minute)
    }

    static func span(_ t: [Token], _ a: Int, _ b: Int) -> NSRange {
        let s = t[a].range.location
        let e = t[b - 1].range.location + t[b - 1].range.length
        return NSRange(location: s, length: e - s)
    }

    static func remove(_ text: String, _ ranges: [NSRange]) -> String {
        var s = text as NSString
        for r in ranges.sorted(by: { $0.location > $1.location }) { s = s.replacingCharacters(in: r, with: "") as NSString }
        var out = s as String
        out = out.replacingOccurrences(of: "\\s+([,.;!?])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "([,;])\\s*[,;]+", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        out = out.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;")))
        return out
    }
}
