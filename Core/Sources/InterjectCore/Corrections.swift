import Foundation

/// Words and short phrases the user has corrected before. The model cannot be told about custom names,
/// so its usual misspellings (single-word or multi-word) are replaced automatically.
public struct Corrections: Codable, Equatable, Sendable {
    public var entries: [String: String]   // key: normalized lowercase misspelling (single or multi-word)
    public init(_ entries: [String: String] = [:]) { self.entries = entries }

    /// Normalizes a misheard phrase into a canonical lookup key.
    public static func normalizeKey(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .map { Self.parts(String($0)).1.lowercased() }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public mutating func set(_ misheard: String, to replacement: String) {
        let key = Self.normalizeKey(misheard)
        let kept = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !kept.isEmpty else { return }
        entries[key] = kept
        let keptKey = Self.normalizeKey(kept)
        if keptKey != key { entries[keptKey] = nil }
    }

    /// Applies single-word and multi-word replacements (longest match first), preserving surrounding punctuation and possessives.
    public func apply(to text: String) -> String {
        guard !entries.isEmpty else { return text }
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let maxLen = entries.keys.map { $0.split(separator: " ").count }.max() ?? 1
        var out: [String] = []
        var i = 0
        while i < words.count {
            var matched = false
            let limit = min(maxLen, words.count - i)
            if limit > 1 {
                for len in stride(from: limit, through: 2, by: -1) {
                    if let replaced = matchSpan(words[i..<(i + len)]) {
                        out.append(replaced)
                        i += len
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                out.append(replaceSingle(words[i]))
                i += 1
            }
        }
        return out.joined(separator: " ")
    }

    /// How many trailing words in `words[start..<end]` form a strict prefix of a multi-word correction key.
    func trailingPrefixLength(in words: [String], from start: Int, to end: Int) -> Int {
        guard !entries.isEmpty, end > start else { return 0 }
        let multiKeys = entries.keys.map { $0.split(separator: " ").map(String.init) }.filter { $0.count > 1 }
        guard let maxLen = multiKeys.map(\.count).max(), maxLen > 1 else { return 0 }
        let cap = min(end - start, maxLen - 1)
        for len in stride(from: cap, through: 1, by: -1) {
            let tail = words[(end - len)..<end].map { Self.parts($0).1.lowercased() }
            if multiKeys.contains(where: { $0.count > len && Array($0.prefix(len)) == tail }) {
                return len
            }
        }
        return 0
    }

    private func replaceSingle(_ w: String) -> String {
        let (pre, core, post) = Self.parts(w)
        guard !core.isEmpty else { return w }
        if let r = entries[core.lowercased()] { return pre + r + post }
        for s in ["'s", "’s"] where core.hasSuffix(s) {
            if let r = entries[core.dropLast(2).lowercased()] { return pre + r + s + post }
        }
        return w
    }

    private func matchSpan(_ span: ArraySlice<String>) -> String? {
        var cores: [String] = []
        var preFirst = "", postLast = ""
        for (offset, w) in span.enumerated() {
            let (pre, core, post) = Self.parts(w)
            guard !core.isEmpty else { return nil }
            if offset == 0 {
                preFirst = pre
                if !post.isEmpty, post.contains(where: { ".?!;:".contains($0) }) { return nil }
            } else if offset == span.count - 1 {
                postLast = post
                if !pre.isEmpty { return nil }
            } else {
                if !pre.isEmpty || !post.isEmpty { return nil }
            }
            cores.append(core)
        }
        let fullKey = cores.map { $0.lowercased() }.joined(separator: " ")
        if let r = entries[fullKey] { return preFirst + r + postLast }
        for s in ["'s", "’s"] where cores.last!.hasSuffix(s) {
            var base = cores
            base[base.count - 1] = String(base[base.count - 1].dropLast(2))
            if let r = entries[base.map { $0.lowercased() }.joined(separator: " ")] {
                return preFirst + r + s + postLast
            }
        }
        return nil
    }

    /// Learns one-word replacements. Skips ordinary words, since replacing those would damage other sentences,
    /// and rewordings, which do not resemble what was heard.
    public mutating func learn(heard: String, kept: String, isOrdinaryWord: (String) -> Bool) -> [(String, String)] {
        let a = heard.split(separator: " ").map { Self.parts(String($0)).1 }, b = kept.split(separator: " ").map { Self.parts(String($0)).1 }
        var learned: [(String, String)] = []
        let diff = b.difference(from: a) { $0.lowercased() == $1.lowercased() }
        var gone: [Int: String] = [:], came: [Int: String] = [:]
        for c in diff { switch c { case let .remove(o, e, _): gone[o] = e; case let .insert(o, e, _): came[o] = e } }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if gone[i] == nil, came[j] == nil { i += 1; j += 1; continue }
            var x: [String] = [], y: [String] = []
            while let w = gone[i] { x.append(w); i += 1 }
            while let w = came[j] { y.append(w); j += 1 }
            guard x.count == y.count else { continue }
            for (w, r) in zip(x, y) where w.count > 2 && r.count > 2 && !isOrdinaryWord(w) && Self.similarity(w, r) >= 0.4 {
                entries[w.lowercased()] = r
                entries[r.lowercased()] = nil
                learned.append((w, r))
            }
        }
        return learned
    }

    public static func parts(_ w: String) -> (String, String, String) {
        let ok: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        guard let f = w.firstIndex(where: ok), let l = w.lastIndex(where: ok) else { return (w, "", "") }
        return (String(w[..<f]), String(w[f...l]), String(w[w.index(after: l)...]))
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        var row = Array(0...y.count)
        for i in x.indices {
            var diag = row[0]; row[0] = i + 1
            for j in y.indices { let t = row[j + 1]; row[j + 1] = min(t + 1, row[j] + 1, diag + (x[i] == y[j] ? 0 : 1)); diag = t }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }
}
