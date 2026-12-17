import Foundation

/// An action triggered by speaking a configured keyword or phrase.
public enum VoiceAction: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case enter
    case shiftEnter
    case commandEnter
    case tab
    case undo
    case stopDictation

    public var title: String {
        switch self {
        case .enter: "Press Return"
        case .shiftEnter: "New Line"
        case .commandEnter: "Send (⌘↩)"
        case .tab: "Press Tab"
        case .undo: "Undo"
        case .stopDictation: "Stop Dictation"
        }
    }

    public var badge: String {
        switch self {
        case .enter: "↩"
        case .shiftEnter: "⇧↩"
        case .commandEnter: "⌘↩"
        case .tab: "⇥"
        case .undo: "⌘Z"
        case .stopDictation: "Stop"
        }
    }
}

/// Maps a spoken trigger phrase (e.g. "okay send") to a `VoiceAction`.
public struct VoiceCommand: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var phrase: String
    public var action: VoiceAction
    public var enabled: Bool

    public init(id: UUID = UUID(), phrase: String, action: VoiceAction, enabled: Bool = true) {
        self.id = id
        self.phrase = phrase
        self.action = action
        self.enabled = enabled
    }

    /// Normalized word tokens used for matching (e.g. "OK, send." -> ["okay", "send"]).
    public var tokens: [String] { Self.tokenize(phrase) }

    public static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { wordKey(String($0)) }.filter { !$0.isEmpty }
    }

    public static func wordKey(_ word: String) -> String {
        let k = Weaver.key(word)
        return k == "ok" ? "okay" : k
    }

    public static let defaults: [VoiceCommand] = [
        VoiceCommand(phrase: "okay send", action: .enter),
        VoiceCommand(phrase: "okay new line", action: .shiftEnter),
        VoiceCommand(phrase: "okay stop", action: .stopDictation),
    ]
}

/// Helper for matching enabled voice commands against a stream of words without leaking trigger prefixes.
struct VoiceCommandMatcher {
    struct Rule {
        let tokens: [String]
        let action: VoiceAction
    }

    let rules: [Rule]   // sorted longest-first so longer phrases take priority
    let maxLength: Int

    init(_ commands: [VoiceCommand]) {
        let built = commands.compactMap { c -> Rule? in
            guard c.enabled else { return nil }
            let t = c.tokens
            return t.isEmpty ? nil : Rule(tokens: t, action: c.action)
        }.sorted { $0.tokens.count > $1.tokens.count }
        rules = built
        maxLength = built.map(\.tokens.count).max() ?? 0
    }

    var isEmpty: Bool { rules.isEmpty }

    /// Longest command matching right at `index` in `keys`, if any.
    func match(in keys: [String], at index: Int) -> (length: Int, action: VoiceAction)? {
        for r in rules {
            let n = r.tokens.count
            guard index + n <= keys.count else { continue }
            var ok = true
            for j in 0..<n where keys[index + j] != r.tokens[j] { ok = false; break }
            if ok { return (n, r.action) }
        }
        return nil
    }

    /// True if `slice` is a strict prefix of any configured command (meaning another word could complete a longer command).
    func isProperPrefix(_ slice: ArraySlice<String>) -> Bool {
        let n = slice.count
        guard n > 0 else { return false }
        for r in rules where r.tokens.count > n {
            var ok = true
            for (a, b) in zip(slice, r.tokens) where a != b { ok = false; break }
            if ok { return true }
        }
        return false
    }

    /// How many words at the end of `keys[start..<end]` could still become a voice command once more words arrive.
    func trailingPrefixLength(in keys: [String], from start: Int, to end: Int) -> Int {
        guard !rules.isEmpty, end > start else { return 0 }
        let cap = min(end - start, max(maxLength - 1, 0))
        guard cap > 0 else { return 0 }
        for len in stride(from: cap, through: 1, by: -1) {
            if isProperPrefix(keys[(end - len)..<end]) { return len }
        }
        return 0
    }
}
