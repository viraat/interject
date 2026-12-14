import Foundation

/// Text that is being dictated and typed into at the same time.
///
/// Speech arrives as segments, each anchored to a range. A segment's text may be rewritten until it is final, but a
/// segment the user has edited is never rewritten, only extended with words that were not on screen yet.
/// Speech always lands at `dictationPoint`, so segments are in document order. All offsets are UTF-16.
public struct TranscriptDocument {
    public struct Edit: Equatable { public let range: NSRange; public let text: String }

    struct Segment {
        let id: Int
        var range: NSRange
        var raw = ""            // last hypothesis from the model
        var stableWords = 0
        var isFinal = false
        var joinsNext = false   // split mid-sentence, so a closing full stop is an artefact
        var followedByTyping = false
        var typedWhileOpen = false
        var openedInTypingRun = false
        var rawAtEdit: String?  // set once the user has edited inside it
        var wasCut = false      // the session has already been told to split here
        var discarded = false   // the user deleted all of it
        var end: Int { range.location + range.length }
    }

    public private(set) var string = NSMutableString()
    public private(set) var dictationPoint = 0
    private(set) var segments: [Segment] = []
    private var typingEnd: Int?   // where the current run of typing ended

    /// Rewrites learned words in a hypothesis.
    public var correct: (String) -> String = { $0 }
    /// True if a capitalised word is an ordinary word that can be lower-cased mid-sentence.
    public var isOrdinaryWord: (String) -> Bool = { _ in false }

    public init() {}
    public var text: String { string as String }

    // MARK: Speech

    public mutating func beginSegment(_ id: Int) {
        var s = Segment(id: id, range: NSRange(location: dictationPoint, length: 0))
        s.openedInTypingRun = typingEnd != nil
        segments.append(s)
    }

    /// New hypothesis for an open segment. `stableWords` is how many leading words are unlikely to change.
    public mutating func update(_ id: Int, text: String, stableWords: Int) -> [Edit] {
        guard let i = segments.firstIndex(where: { $0.id == id }), !segments[i].isFinal, segments[i].rawAtEdit == nil,
              !segments[i].discarded else { return [] }
        segments[i].raw = text
        segments[i].stableWords = stableWords
        return render(i)
    }

    public mutating func finish(_ id: Int, text: String, joinsNext: Bool = false) -> [Edit] {
        guard let i = segments.firstIndex(where: { $0.id == id }), !segments[i].isFinal else { return [] }
        segments[i].isFinal = true
        segments[i].joinsNext = joinsNext
        guard !segments[i].discarded else { return [] }
        guard let shown = segments[i].rawAtEdit else {
            segments[i].raw = text
            return render(i)
        }
        // Edited: keep what is there and add only the words the user had not seen.
        var missing = Self.words(after: shown, in: text)
        if joinsNext, missing.hasSuffix(".") { missing.removeLast() }
        guard !missing.isEmpty else { return [] }
        let at = segments[i].end
        var add = correct(missing)
        if let p = char(before: at), !p.isWhitespace { add = " " + add }
        if let n = char(at: at), n.isLetter || n.isNumber { add += " " }
        return replace(NSRange(location: at, length: 0), with: add, owner: i).map { [$0] } ?? []
    }

    /// Where not-yet-stable words are, for drawing them dimmed.
    public var tentativeRanges: [NSRange] {
        segments.compactMap { s in
            guard !s.isFinal, s.rawAtEdit == nil, s.range.length > 0 else { return nil }
            var left = s.stableWords, at = s.range.location, inWord = false
            while at < s.end {
                let space = char(at: at)!.isWhitespace
                if inWord && space { left -= 1 }
                if !space && !inWord && left <= 0 { break }
                inWord = !space
                at += 1
            }
            return at < s.end ? NSRange(location: at, length: s.end - at) : nil
        }
    }

    // MARK: Typing

    /// The text to insert for something typed at `range`: adds the space people leave out after dictated words.
    public func spaced(_ typed: String, at range: NSRange) -> String {
        guard range.length == 0, let f = typed.unicodeScalars.first, CharacterSet.alphanumerics.contains(f),
              typingEnd != range.location, let p = char(before: range.location), !p.isWhitespace, !"([{\"“‘/-@#".contains(p),
              segments.contains(where: { $0.range.length > 0 && $0.end == range.location && $0.rawAtEdit == nil }) else { return typed }
        return " " + typed
    }

    /// Records an edit made by the user. `cutsSpeech` is true when words spoken from now on belong after the edit.
    /// `edits` are follow-up changes to apply.
    public mutating func userEdit(_ range: NSRange, with text: String) -> (cutsSpeech: Bool, edits: [Edit]) {
        let a = range.location, b = a + range.length, k = (text as NSString).length, delta = k - range.length
        let inRun = typingEnd == a && range.length == 0
        var cut: Int?, rerender: Int?
        string.replaceCharacters(in: range, with: text)
        // Empty segments here that began before this typing stay put, and so does everything older than them.
        let staying = segments.lastIndex { $0.range == NSRange(location: a, length: 0) && !(inRun && $0.openedInTypingRun) } ?? -1
        for i in segments.indices {
            let s = segments[i].range.location, e = segments[i].end, open = !segments[i].isFinal
            if a == b {
                if s == e && s == a {
                    // Nothing on screen yet. Speech that began before this typing goes ahead of it.
                    if i > staying { segments[i].range.location += k }
                    else if open { cut = i; segments[i].followedByTyping = true; segments[i].typedWhileOpen = true }
                } else if a == e {
                    if open { cut = i; segments[i].typedWhileOpen = true; segments[i].followedByTyping = true; rerender = i }
                } else if a <= s { segments[i].range.location += k }
                else if a < e { touch(i); segments[i].range.length += k; if open { cut = i } }
            } else if e <= a { continue }
            else if s >= b { segments[i].range.location += delta }
            else if s >= a && e <= b {
                segments[i].range = NSRange(location: a, length: 0)
                segments[i].discarded = true; if open { cut = i }
                if s == a && e == b && k > 0 { segments[i].range.length = k; segments[i].discarded = false; touch(i) }
            } else {
                touch(i); if open { cut = i }
                if s <= a && b <= e { segments[i].range.length += delta }
                else if s < a { segments[i].range.length = a - s }
                else { segments[i].range = NSRange(location: a + k, length: e - b) }
            }
        }
        if dictationPoint >= b { dictationPoint += delta } else if dictationPoint > a { dictationPoint = a + k }
        typingEnd = k > 0 ? a + k : nil
        if a == b, let f = text.first, f.isLetter || f.isNumber {   // carrying on from dictated words, perhaps after a space
            var p = a
            while let c = char(before: p), c == " " { p -= 1 }
            if let i = segments.lastIndex(where: { $0.range.length > 0 }), segments[i].end == p, segments[i].rawAtEdit == nil {
                segments[i].followedByTyping = true; rerender = i
            }
        }
        // Only the newest segment is still being spoken, and only the first keystroke should split it.
        var cuts = false
        if let i = cut, i == segments.count - 1, !segments[i].wasCut { segments[i].wasCut = true; cuts = true }
        return (cuts, rerender.map { render($0) } ?? [])
    }

    /// Call when typing has paused; the next keystroke then counts as coming after any speech since.
    public mutating func endTypingRun() {
        typingEnd = nil
        for i in segments.indices { segments[i].openedInTypingRun = false }
    }
    public var isTyping: Bool { typingEnd != nil }

    /// What the model wrote and what the user turned it into, for segments the user edited.
    public var corrections: [(heard: String, kept: String)] {
        segments.compactMap { s in
            guard let raw = s.rawAtEdit, s.range.length > 0 else { return nil }
            return (raw, string.substring(with: s.range))
        }
    }

    // MARK: Rendering

    private mutating func touch(_ i: Int) {
        if segments[i].rawAtEdit == nil { segments[i].rawAtEdit = segments[i].raw }
    }

    private mutating func render(_ i: Int) -> [Edit] {
        let s = segments[i]
        guard s.rawAtEdit == nil, !s.discarded else { return [] }
        var t = correct(s.raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if t.hasSuffix("."), !t.hasSuffix(".."), s.joinsNext || (s.followedByTyping && (s.typedWhileOpen || Self.leadsOn(t))) {
            t.removeLast()
        }
        if !t.isEmpty {
            var p = s.range.location - 1
            while p >= 0, char(at: p)!.isWhitespace, char(at: p) != "\n" { p -= 1 }
            if p >= 0, !".?!\n:\"”".contains(char(at: p)!) { t = lowercasedStart(t) }
            if let before = char(before: s.range.location), !before.isWhitespace, !"([{\"“‘".contains(before),
               !",.?!;:)".contains(t.first!) { t = " " + t }
            if let after = char(at: s.end), after.isLetter || after.isNumber { t += " " }
        }
        return replace(s.range, with: t, owner: i).map { [$0] } ?? []
    }

    /// Replaces text inside segment `owner`, moving everything after it, and returns the smallest equivalent edit.
    private mutating func replace(_ range: NSRange, with text: String, owner i: Int) -> Edit? {
        let old = string.substring(with: range) as NSString, new = text as NSString
        guard !old.isEqual(to: text) else { return nil }
        var p = 0
        while p < min(old.length, new.length), old.character(at: p) == new.character(at: p) { p += 1 }
        var q = 0
        while q < min(old.length, new.length) - p, old.character(at: old.length - 1 - q) == new.character(at: new.length - 1 - q) { q += 1 }
        // Never split a surrogate pair.
        while p > 0, UTF16.isLeadSurrogate(old.character(at: p - 1)) { p -= 1 }
        while q > 0, UTF16.isTrailSurrogate(old.character(at: old.length - q)) { q -= 1 }
        let edit = Edit(range: NSRange(location: range.location + p, length: old.length - p - q),
                        text: new.substring(with: NSRange(location: p, length: new.length - p - q)))
        string.replaceCharacters(in: edit.range, with: edit.text)
        let delta = new.length - old.length, end = range.location + range.length
        segments[i].range.length += delta
        for j in segments.indices where j > i { segments[j].range.location += delta }
        if dictationPoint >= end { dictationPoint += delta }
        if let t = typingEnd, t > range.location || (t == range.location && range.length > 0 && t >= end) { typingEnd = t + delta }
        return edit
    }

    private func char(at i: Int) -> Character? {
        guard i >= 0, i < string.length else { return nil }
        return UnicodeScalar(string.character(at: i)).map(Character.init) ?? "\u{FFFD}"
    }
    private func char(before i: Int) -> Character? { char(at: i - 1) }

    private func lowercasedStart(_ t: String) -> String {
        let word = String(t.prefix { $0.isLetter || $0 == "'" || $0 == "’" })
        guard word.count > 0, word != "I", !word.hasPrefix("I'"), !word.hasPrefix("I’"),
              word.dropFirst().allSatisfy({ !$0.isUppercase }), isOrdinaryWord(word) else { return t }
        return t.prefix(1).lowercased() + t.dropFirst()
    }

    /// True if a sentence cannot normally end on its last word, so typing after it continues the sentence.
    static func leadsOn(_ t: String) -> Bool {
        let last = key(String(t.split(separator: " ").last ?? ""))
        return ["a", "an", "the", "and", "or", "but", "with", "to", "of", "for", "from", "by", "at", "in", "on", "is", "was", "are", "were",
                "my", "our", "your", "his", "her", "their", "called", "named", "met", "asked", "tell", "told", "ask", "via", "than", "as", "like",
                "about", "into", "between", "dear", "hi", "hey"].contains(last)
    }

    static func key(_ w: String) -> String { w.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The words of `full` that come after the last word of `shown`, by longest common subsequence.
    static func words(after shown: String, in full: String) -> String {
        let a = shown.split(separator: " ").map(String.init), b = full.split(separator: " ").map(String.init)
        guard !a.isEmpty else { return full }
        let x = a.map(key), y = b.map(key)
        var n = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in x.indices { for j in y.indices { n[i + 1][j + 1] = x[i] == y[j] ? n[i][j] + 1 : max(n[i][j + 1], n[i + 1][j]) } }
        var i = x.count, j = y.count, last: (Int, Int)?
        while i > 0, j > 0 {
            if x[i - 1] == y[j - 1], n[i][j] == n[i - 1][j - 1] + 1 { last = (i, j); break }
            if n[i - 1][j] >= n[i][j - 1] { i -= 1 } else { j -= 1 }
        }
        // Words shown after the last match were heard differently the second time: skip as many.
        let from = last.map { $0.1 + (x.count - $0.0) } ?? x.count
        return from < b.count ? b[from...].joined(separator: " ") : ""
    }
}
