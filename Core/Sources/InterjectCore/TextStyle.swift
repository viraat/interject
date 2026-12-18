import Foundation

/// Controls punctuation, capitalization, and vocal filler cleanup applied to transcribed speech.
public struct TextStyle: Codable, Equatable, Sendable {
    public var allowPeriods = true
    public var allowEllipses = true
    public var informal = false
    public var stripFillers = false

    public init(allowPeriods: Bool = true, allowEllipses: Bool = true, informal: Bool = false, stripFillers: Bool = false) {
        self.allowPeriods = allowPeriods
        self.allowEllipses = allowEllipses
        self.informal = informal
        self.stripFillers = stripFillers
    }

    var isDefault: Bool { allowPeriods && allowEllipses && !informal && !stripFillers }

    /// True if `word` is a pure vocal hesitation filler (um, uh, ah, uhm, erm, hmm, mmm, etc.).
    public static func isFiller(_ word: String, afterDigit: Bool = false) -> Bool {
        let (_, core, _) = Corrections.parts(word)
        guard !core.isEmpty else { return false }
        // Keep uppercase acronyms like "ER" or measurements like "5 mm".
        if core == "ER" || (afterDigit && core.lowercased() == "mm") { return false }
        let chars = Array(core.lowercased())
        guard chars.count >= 2 else { return false }
        switch (chars[0], chars[1]) {
        case ("u", "m"): return chars.dropFirst(1).allSatisfy { $0 == "m" }
        case ("u", "h"):
            let rest = chars.dropFirst(2)
            if rest.isEmpty { return true }
            // uhh..., uhm...
            if rest.allSatisfy({ $0 == "h" }) { return true }
            return rest.allSatisfy { $0 == "m" }
        case ("a", "h"): return chars.dropFirst(1).allSatisfy { $0 == "h" }
        case ("e", "r"): return chars.count >= 3 && chars[2] == "m" && chars.dropFirst(2).allSatisfy { $0 == "m" }
        case ("h", "m"): return chars.dropFirst(1).allSatisfy { $0 == "m" }
        case ("m", "m"): return chars.count >= 3 && chars.allSatisfy { $0 == "m" }
        default: return false
        }
    }

    /// Cleans a standalone trailing-punctuation fragment flushed via `owesPunctuation`.
    func cleanTrailingPunctuation(_ raw: String, beforeWordEndedWithInternalDot: Bool = false) -> String {
        var p = raw
        if !allowEllipses || informal {
            p = Self.stripEllipses(p)
        }
        if informal {
            p = String(p.filter { ch in
                if ch == "?" { return true }
                if ch == "." { return allowPeriods }
                return false
            })
        } else if !allowPeriods, !beforeWordEndedWithInternalDot {
            p = String(p.filter { $0 != "." })
        }
        return p
    }

    /// Transforms a slice of raw words into cleaned display words according to this style.
    /// `droppedLeadingFiller` reports whether a filler at index 0 was removed (so the caller can restore sentence-start casing).
    func transform(
        _ words: [String],
        isSegmentStart: Bool,
        isOrdinaryWord: (String) -> Bool
    ) -> (words: [String], droppedLeadingFiller: Bool) {
        guard !isDefault else { return (words, false) }

        var result: [String] = []
        var droppedLeading = false
        var sawRealWord = false

        for raw in words {
            var token = raw
            if !allowEllipses || informal {
                // Split glued ellipses ("wait...what") into separate words first.
                let parts = Self.splitGluedEllipses(token)
                if parts.count > 1 {
                    for sub in parts {
                        processWord(sub, isSegmentStart: isSegmentStart, isOrdinaryWord: isOrdinaryWord,
                                    into: &result, sawRealWord: &sawRealWord, droppedLeading: &droppedLeading)
                    }
                    continue
                }
                token = Self.stripEllipses(token)
            }
            processWord(token, isSegmentStart: isSegmentStart, isOrdinaryWord: isOrdinaryWord,
                        into: &result, sawRealWord: &sawRealWord, droppedLeading: &droppedLeading)
        }
        return (result, droppedLeading)
    }

    private func processWord(
        _ raw: String,
        isSegmentStart: Bool,
        isOrdinaryWord: (String) -> Bool,
        into result: inout [String],
        sawRealWord: inout Bool,
        droppedLeading: inout Bool
    ) {
        let token = raw.trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else { return }

        // Drop standalone punctuation left behind after stripping ellipses or in informal mode.
        if token.allSatisfy({ !($0.isLetter || $0.isNumber) }) {
            let cleaned = cleanTrailingPunctuation(token)
            if !cleaned.isEmpty, !result.isEmpty { result[result.count - 1] += cleaned }
            return
        }

        if stripFillers {
            let prevHadDigit = result.last?.last?.isNumber ?? false
            if Self.isFiller(token, afterDigit: prevHadDigit) {
                if !sawRealWord { droppedLeading = true }
                // Remove an orphaned pause comma/dash on the word right before a hesitation ("I think, uh, we").
                if var prev = result.last {
                    while let last = prev.last, ",;:—–-".contains(last) { prev.removeLast() }
                    result[result.count - 1] = prev
                }
                return
            }
        }

        var (pre, core, post) = Corrections.parts(token)
        guard !core.isEmpty else { return }

        if informal {
            pre = String(pre.filter { "([@#".contains($0) })
            post = cleanTrailingPunctuation(post, beforeWordEndedWithInternalDot: core.contains("."))
            if shouldLowercaseInformal(core, isOrdinaryWord: isOrdinaryWord) {
                core = core.prefix(1).lowercased() + core.dropFirst()
            }
        } else {
            if !allowPeriods, !core.contains(".") {
                post = String(post.filter { $0 != "." })
            }
            // If we stripped a leading filler at the start of a new sentence ("Um, we" -> "We"), restore capital letter.
            if !sawRealWord, droppedLeading, isSegmentStart, let first = core.first, first.isLowercase {
                core = first.uppercased() + core.dropFirst()
            }
        }

        sawRealWord = true
        result.append(pre + core + post)
    }

    private func shouldLowercaseInformal(_ word: String, isOrdinaryWord: (String) -> Bool) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        // Always keep "I" and its contractions ("I'm", "I'll", "I've", "I'd").
        if word == "I" || word.hasPrefix("I'") || word.hasPrefix("I’") { return false }
        // Keep ALL-CAPS acronyms (API, GPU, OK) and CamelCase identifiers (iPhone, GitHub).
        if word.dropFirst().contains(where: \.isUppercase) { return false }
        return isOrdinaryWord(word)
    }

    private static func stripEllipses(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "…", with: "")
        while t.contains("...") { t = t.replacingOccurrences(of: "...", with: "") }
        while t.contains("..") { t = t.replacingOccurrences(of: "..", with: "") }
        return t
    }

    private static func splitGluedEllipses(_ s: String) -> [String] {
        let normalized = s.replacingOccurrences(of: "…", with: "...")
        guard normalized.contains("...") else { return [s] }
        let pieces = normalized.components(separatedBy: "...").filter { !$0.isEmpty }
        return pieces.isEmpty ? [""] : pieces
    }
}
