import Foundation

/// Decides what to type into the user's app, and when, while they speak and type at the same time.
///
/// Text is only ever added at the caret, never rewritten, so a word is typed once it has settled. If the user presses a
/// key while speech is still being worked out, the key is held for a moment so that words spoken before it land before
/// it. Words spoken while the user is typing wait until they pause, so they never split a typed word.
public struct Weaver {
    public enum Key: Equatable {
        case text(String), backspace, wordBackspace, enter
        case other          // moves the caret or does something else we cannot follow
    }
    /// In order: text to type, voice-command actions, and the point where every held key goes back to the app.
    public enum Output: Equatable { case type(String), action(VoiceAction), release }

    public struct Options {
        public var typingPause = 0.45       // after a letter, how long until speech may continue
        public var typingPauseAfterSpace = 0.2
        public var maxHold = 0.6            // a key never waits longer than this
        public var holdBack = 0             // newest words kept back even when they look settled
        public init() {}
    }

    private struct Segment {
        let id: Int
        var words: [String] = [], stable = 0, isFinal = false, joinsNext = false
        var typed: [String] = []            // raw words already typed
        var owesPunctuation = false         // the last typed word went out without what followed it
        var emittedAny = false              // at least one non-filler word has been typed from this segment
        var droppedLeadingFiller = false    // an earlier pass stripped a leading filler before any word was emitted
        var typedBefore: [String]?          // what had been typed when the final text arrived
        var carried = 0                     // how many of `typed` came from the segment before, which was split early
    }

    private let options: Options
    private var segments: [Segment] = []
    private var carry: [String] = []        // words typed early that belong to the next segment
    private var fullStop = false            // a closing full stop, kept back until we know what follows
    private var held: [Key] = [], heldSince = 0.0, boundary: Int?
    private var typing = false, lastKey = -Double.infinity
    private var speechLast = false          // the text before the caret came from speech
    /// Text before the caret as far as it is known; nil after the caret has moved.
    public private(set) var context: String?
    /// Everything spoken, and the same stretch of text as the user left it, for learning corrections.
    public private(set) var spoken = ""
    private var heard = "", kept = ""
    private var lessons: [(heard: String, kept: String)] = []

    public var correct: (String) -> String = { $0 }
    public var wordCorrections = Corrections()
    public var style = TextStyle()
    public var isOrdinaryWord: (String) -> Bool = { _ in false }
    public var commands: [VoiceCommand] = [] { didSet { matcher = VoiceCommandMatcher(commands) } }
    private var matcher = VoiceCommandMatcher([])

    private func applyCorrections(_ text: String) -> String {
        let first = wordCorrections.entries.isEmpty ? text : wordCorrections.apply(to: text)
        return correct(first)
    }

    public init(options: Options = .init()) { self.options = options }

    public var isHolding: Bool { !held.isEmpty }
    public var isTyping: Bool { typing }
    /// True when there are words that could be typed now if the caret is in a text box.
    public var hasSpeech: Bool { !segments.isEmpty || fullStop }
    /// Words heard so far that have not been typed into the text box yet, for live preview in the HUD.
    public var pendingText: String {
        var parts: [String] = []
        for s in segments {
            if s.carried > 0, !s.isFinal, s.words.count <= s.carried { continue }
            let from = Self.resume(after: s.typed, in: s.words, strict: s.carried > 0)
            if from < s.words.count {
                let cleaned = style.transform(Array(s.words[from...]), isSegmentStart: !s.emittedAny, isOrdinaryWord: isOrdinaryWord).words
                if !cleaned.isEmpty {
                    parts.append(applyCorrections(cleaned.joined(separator: " ")))
                }
            }
        }
        return parts.joined(separator: " ")
    }
    /// The caret moved, or keys went to the app without passing through here.
    public mutating func loseContext() { closeLesson(); context = nil; speechLast = false; typing = false }
    public mutating func setContext(_ before: String?) { if context == nil { context = before } }

    // MARK: Speech

    public mutating func receive(_ e: LiveSession.Event) {
        switch e {
        case let .began(id): segments.append(Segment(id: id)); if !carry.isEmpty { takeCarry() }
        case let .partial(id, text, stable):
            guard !isHolding, let i = segments.firstIndex(where: { $0.id == id && !$0.isFinal }) else { return }
            segments[i].words = Self.split(text); segments[i].stable = stable
        case let .final(id, text, joins):
            guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
            segments[i].words = Self.split(text); segments[i].isFinal = true; segments[i].joinsNext = joins
            segments[i].typedBefore = segments[i].typed
        case let .cut(before): if isHolding, boundary == nil { boundary = before }
        case .speaking, .failed: break
        }
    }

    // MARK: Keys

    /// A key the user pressed. `hold` means the key must not reach the app until `.release`; `cut` means the session
    /// should split the speech at this moment.
    public mutating func press(_ k: Key, at now: Double) -> (hold: Bool, cut: Bool, output: [Output]) {
        if isHolding { held.append(k); lastKey = now; return (true, false, []) }
        let inRun = typing && now - lastKey < pause
        lastKey = now
        if !inRun, segments.contains(where: { !$0.isFinal || !$0.words.isEmpty }) {
            held = [k]; heldSince = now; boundary = nil
            return (true, true, [])
        }
        let before = lead(k)
        apply(k)
        return before.isEmpty ? (false, false, []) : (true, false, before + [.release])
    }

    /// Call often, and after every event. Returns what to do now.
    public mutating func advance(to now: Double) -> [Output] {
        var out: [Output] = []
        if isHolding {
            let late = now - heldSince >= options.maxHold
            let limit = boundary ?? Int.max
            if !late, boundary == nil || segments.contains(where: { $0.id < limit && !$0.isFinal }) { return [] }
            while let s = segments.first, s.id < limit {
                out += type(0, all: true)
                guard s.isFinal else { break }   // too late: the rest of it follows the key
                drop()
            }
            out += lead(held[0])
            held.forEach { apply($0) }
            held = []; boundary = nil
            return out + [.release]
        }
        if typing, now - lastKey < pause { return [] }
        typing = false
        while let s = segments.first {
            out += type(0, all: s.isFinal)
            guard s.isFinal else { break }
            drop()
        }
        return out
    }

    /// Types everything left. Call after the session has delivered its last text.
    public mutating func finish() -> [Output] {
        var out = isHolding ? advance(to: .infinity) : []
        typing = false
        while !segments.isEmpty { out += type(0, all: true); drop() }
        out += closeSentence()
        closeLesson()
        return out
    }

    /// What the model wrote and what the user turned it into.
    public var corrections: [(heard: String, kept: String)] { lessons }

    private var pause: Double {
        let c = context?.last
        return c.map { $0.isLetter || $0.isNumber } ?? true ? options.typingPause : options.typingPauseAfterSpace
    }

    /// What has to be typed before key `k` reaches the app.
    private mutating func lead(_ k: Key) -> [Output] {
        switch k {
        case let .text(t):
            fullStop = false   // it is not on screen, so someone typing on is carrying on the sentence
            guard speechLast, let f = t.first, f.isLetter || f.isNumber, let p = context?.last, !p.isWhitespace, !Self.opens(p),
                  !(Self.noSpaces(p) && Self.noSpaces(f)) else { return [] }
            add(" ")
            return [.type(" ")]
        case .backspace, .wordBackspace: fullStop = false; return []
        case .enter, .other: return closeSentence()
        }
    }

    private mutating func apply(_ k: Key) {
        speechLast = false
        switch k {
        case let .text(t): typing = true; add(t)
        case .backspace: typing = true; if context?.isEmpty == false { context!.removeLast() } else { context = nil }; if !kept.isEmpty { kept.removeLast() }
        case .wordBackspace: typing = true; context = context.flatMap(Self.droppingWord); kept = Self.droppingWord(kept) ?? ""
        case .enter: typing = false; closeLesson(); context = "\n"
        case .other: typing = false; closeLesson(); context = nil
        }
    }

    private mutating func add(_ t: String) {
        context = String(((context ?? "") + t).suffix(400))
        kept += t
    }
    private mutating func closeLesson() {
        if !heard.isEmpty { lessons.append((heard, kept)) }
        heard = ""; kept = ""
    }
    private mutating func closeSentence() -> [Output] {
        guard fullStop else { return [] }
        fullStop = false
        guard style.allowPeriods else { return [] }
        add("."); spoken += "."; heard += "."
        return [.type(".")]
    }

    // MARK: Turning words into text

    /// Removes the first segment. Live text can run past the place where long speech was split; those words belong to
    /// the next segment, which must not type them again.
    private mutating func drop() {
        let s = segments.removeFirst()
        guard s.joinsNext, s.isFinal, let past = s.typedBefore else { return }
        carry = Array(past[Self.resume(after: s.words, in: past)...])
        takeCarry()
    }
    private mutating func takeCarry() {
        guard !segments.isEmpty, segments[0].typed.isEmpty else { return }
        segments[0].typed = carry; segments[0].carried = carry.count
        carry = []
    }

    private mutating func type(_ i: Int, all: Bool) -> [Output] {
        let s = segments[i]
        if s.carried > 0, !all, s.words.count <= s.carried { return [] }   // too little to compare yet
        let from = Self.resume(after: s.typed, in: s.words, strict: s.carried > 0)
        let limit = all ? s.words.count : min(s.stable, s.words.count - options.holdBack), done = all && s.isFinal
        if matcher.isEmpty {
            let hold = done ? 0 : wordCorrections.trailingPrefixLength(in: s.words, from: from, to: limit)
            let emitTo = limit - hold
            return emitPlain(i, from: from, to: emitTo, done: done && hold == 0)
        }
        let keys = s.words.map(VoiceCommand.wordKey)
        var outputs: [Output] = []
        var pos = from
        var afterAction = false

        while pos < limit {
            // Find the earliest confirmed voice command in pos..<limit.
            var found: (start: Int, length: Int, action: VoiceAction)?
            var holdAt: Int?
            var idx = pos
            while idx < limit {
                if let m = matcher.match(in: keys, at: idx) {
                    if !done, idx + m.length == limit, matcher.isProperPrefix(keys[idx..<limit]) {
                        holdAt = idx
                    } else {
                        found = (idx, m.length, m.action)
                    }
                    break
                }
                idx += 1
            }

            if let hit = found {
                outputs += emitRange(i, from: pos, to: hit.start, done: false, beforeCommand: true, afterAction: afterAction)
                if hit.action == .enter || hit.action == .commandEnter {
                    outputs += closeSentence()
                }
                outputs.append(.action(hit.action))
                applyAction(hit.action)
                pos = hit.start + hit.length
                segments[i].typed = Array(s.words[..<pos])
                segments[i].carried = 0
                segments[i].owesPunctuation = false
                afterAction = true
            } else {
                let cmdHold = done ? 0 : matcher.trailingPrefixLength(in: keys, from: pos, to: limit)
                let corrHold = done ? 0 : wordCorrections.trailingPrefixLength(in: s.words, from: pos, to: limit)
                let cap = holdAt ?? (limit - max(cmdHold, corrHold))
                let finishHere = done && cap == limit
                outputs += emitRange(i, from: pos, to: cap, done: finishHere, beforeCommand: false, afterAction: afterAction)
                break
            }
        }
        if pos >= limit, done {
            outputs += emitRange(i, from: pos, to: pos, done: true, beforeCommand: false, afterAction: afterAction)
        }
        return outputs
    }

    private mutating func emitPlain(_ i: Int, from: Int, to: Int, done: Bool) -> [Output] {
        emitRange(i, from: from, to: to, done: done, beforeCommand: false, afterAction: false)
    }

    private mutating func emitRange(_ i: Int, from: Int, to: Int, done: Bool, beforeCommand: Bool, afterAction: Bool) -> [Output] {
        let s = segments[i]
        var out = ""
        let rawSlice = to > from ? Array(s.words[from..<to]) : []
        let styled = style.transform(rawSlice, isSegmentStart: !s.emittedAny, isOrdinaryWord: isOrdinaryWord)
        let skippedLeadingFillerNow = styled.droppedLeadingFiller || (to > from && styled.words.isEmpty)

        // What followed the last typed word is known once another word, a command, or the final text arrives.
        if s.owesPunctuation, to > from || done || beforeCommand {
            segments[i].owesPunctuation = false
            if from > 0, Self.key(s.words[from - 1]) == Self.key(s.typed.last ?? ""),
               !(style.stripFillers && TextStyle.isFiller(s.words[from - 1])) {
                let prevCore = Corrections.parts(s.words[from - 1]).1
                var p = style.cleanTrailingPunctuation(Self.trailing(s.words[from - 1]), beforeWordEndedWithInternalDot: prevCore.contains("."))
                if (beforeCommand && to <= from) || skippedLeadingFillerNow {
                    p = Self.keepSentencePunctuation(p)
                }
                if !p.isEmpty { out += say(p, ends: done && to <= from, i) }
            }
        }
        if to > from {
            segments[i].typed = Array(s.words[..<to]); segments[i].carried = 0
            if styled.words.isEmpty {
                if !s.emittedAny, styled.droppedLeadingFiller { segments[i].droppedLeadingFiller = true }
            } else {
                var new = applyCorrections(styled.words.joined(separator: " "))
                let isFirstEmit = !s.emittedAny
                if isFirstEmit {
                    for case let .type(x) in closeSentence() { out += x }
                    if !style.informal {
                        if let p = context?.last(where: { $0 != " " }), !".?!\n:\"”。？！".contains(p) {
                            new = lowercasedStart(new)
                        } else if (s.droppedLeadingFiller || styled.droppedLeadingFiller), let first = new.first, first.isLowercase {
                            new = first.uppercased() + new.dropFirst()
                        }
                    }
                } else if !style.informal, afterAction, context?.last == "\n", let first = new.first, first.isLowercase {
                    new = first.uppercased() + new.dropFirst()
                }
                if let p = context?.last, !p.isWhitespace, let f = new.first, (!isFirstEmit && !afterAction) || !Self.opens(p), !",.?!;:)".contains(f),
                   !(Self.noSpaces(p) && Self.noSpaces(f)) { new = " " + new }
                segments[i].emittedAny = true
                segments[i].droppedLeadingFiller = false
                if beforeCommand {
                    let tail = Self.trailing(new)
                    let kept = Self.keepSentencePunctuation(tail)
                    if kept.count < tail.count {
                        new.removeLast(tail.count - kept.count)
                    }
                    segments[i].owesPunctuation = false
                } else if !done {
                    let endedWithFiller = style.stripFillers && (rawSlice.last.map { TextStyle.isFiller($0) } ?? false)
                    if !endedWithFiller {
                        new.removeLast(Self.trailing(new).count)
                        segments[i].owesPunctuation = true
                    }
                }
                out += say(new, ends: done, i)
            }
        }
        return out.isEmpty ? [] : [.type(out)]
    }

    private mutating func applyAction(_ action: VoiceAction) {
        switch action {
        case .enter, .shiftEnter, .commandEnter:
            fullStop = false; closeLesson(); context = "\n"; speechLast = false
        case .tab, .undo:
            fullStop = false; loseContext()
        case .stopDictation:
            fullStop = false; closeLesson(); speechLast = false
        }
    }

    private static func keepSentencePunctuation(_ p: String) -> String {
        p.filter { ".?!\"”’)".contains($0) }
    }

    /// Records spoken text. At the end of a segment, keeps back a closing full stop.
    private mutating func say(_ text: String, ends: Bool, _ i: Int) -> String {
        var t = text
        if ends, Self.trailing(t) == "." { t.removeLast(); fullStop = style.allowPeriods && !segments[i].joinsNext }
        guard let f = t.first else { return "" }
        let gap = f.isWhitespace || ",.?!;:…—".contains(f) ? "" : " "
        spoken += (spoken.isEmpty ? "" : gap) + t
        heard += (heard.isEmpty ? "" : gap) + t
        add(t); speechLast = true
        return t
    }

    private func lowercasedStart(_ t: String) -> String {
        let word = String(t.prefix { $0.isLetter || $0 == "'" || $0 == "’" })
        guard word.count > 0, word != "I", !word.hasPrefix("I'"), !word.hasPrefix("I’"),
              word.dropFirst().allSatisfy({ !$0.isUppercase }), isOrdinaryWord(word) else { return t }
        return t.prefix(1).lowercased() + t.dropFirst()
    }

    static func split(_ t: String) -> [String] { t.split(whereSeparator: \.isWhitespace).map(String.init) }
    static func key(_ w: String) -> String { w.lowercased().filter { $0.isLetter || $0.isNumber } }
    static func trailing(_ w: String) -> String { String(w.reversed().prefix { ".,?!;:…—\"”’)".contains($0) }.reversed()) }
    private static func opens(_ c: Character) -> Bool { "([{\"“‘/-@#".contains(c) }
    /// Chinese and Japanese characters, which are written without spaces.
    private static func noSpaces(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x2E80...0xABFF).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFF00...0xFFEF).contains(v)
    }
    private static func droppingWord(_ t: String) -> String? {
        var t = t
        while let c = t.last, !(c.isLetter || c.isNumber) { t.removeLast() }
        while let c = t.last, c.isLetter || c.isNumber { t.removeLast() }
        return t.isEmpty ? nil : t
    }

    /// Where in `full` to carry on after `typed`: the end of the stretch from its start that is closest to `typed`,
    /// by edit distance. Of equals, the one nearest in length.
    /// `strict` wants at least half the words to match, and otherwise starts from the beginning.
    static func resume(after typed: [String], in full: [String], strict: Bool = false) -> Int {
        guard !typed.isEmpty else { return 0 }
        let x = typed.map(key), y = full.map(key)
        if y.count >= x.count, Array(y[..<x.count]) == x { return x.count }
        var row = Array(0...y.count)
        for i in x.indices {
            var diagonal = row[0]; row[0] = i + 1
            for j in y.indices { let up = row[j + 1]; row[j + 1] = min(up + 1, row[j] + 1, diagonal + (x[i] == y[j] ? 0 : 1)); diagonal = up }
        }
        let best = row.indices.min { (row[$0], abs($0 - x.count)) < (row[$1], abs($1 - x.count)) }!
        return strict && row[best] * 2 > x.count ? 0 : best
    }
}
