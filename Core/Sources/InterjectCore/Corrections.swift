import Foundation

/// Words the user has corrected before. The model cannot be told about names, so its usual misspelling is replaced.
public struct Corrections: Codable, Equatable {
    public var entries: [String: String]   // key: the misspelling, lower-cased
    public init(_ entries: [String: String] = [:]) { self.entries = entries }

    public func apply(to text: String) -> String {
        guard !entries.isEmpty else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { w -> String in
            let (pre, core, post) = Self.parts(String(w))
            if let r = entries[core.lowercased()] { return pre + r + post }
            for s in ["'s", "’s"] where core.hasSuffix(s) {
                if let r = entries[core.dropLast(2).lowercased()] { return pre + r + s + post }
            }
            return String(w)
        }.joined(separator: " ")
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

    static func parts(_ w: String) -> (String, String, String) {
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
