import XCTest
@testable import InterjectCore

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {   // splitmix64
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Drives a document the way the text view does and checks the two never disagree.
private struct Desk {
    var doc = TranscriptDocument(), view = NSMutableString()
    init() { doc.isOrdinaryWord = { ["Yesterday", "The", "And", "To", "About", "We"].contains($0) } }
    mutating func apply(_ e: [TranscriptDocument.Edit]) {
        for x in e { view.replaceCharacters(in: x.range, with: x.text) }
        XCTAssertEqual(view as String, doc.text)
    }
    mutating func say(_ id: Int, _ t: String, stable: Int = 0) { apply(doc.update(id, text: t, stableWords: stable)) }
    mutating func end(_ id: Int, _ t: String, joins: Bool = false) { apply(doc.finish(id, text: t, joinsNext: joins)) }
    @discardableResult mutating func edit(_ at: Int, _ n: Int = 0, _ t: String) -> Bool {
        let r = NSRange(location: at, length: n), t = doc.spaced(t, at: r)
        view.replaceCharacters(in: r, with: t)
        let u = doc.userEdit(r, with: t)
        apply(u.edits)
        return u.cutsSpeech
    }
    /// Types at the end, one key at a time.
    mutating func type(_ t: String) { for c in t { edit(view.length, 0, String(c)) } }
    func at(_ s: String) -> NSRange { view.range(of: s) }
}

final class DocumentTests: XCTestCase {
    func testTypedNameBetweenSpeech() {
        var d = Desk()
        d.doc.beginSegment(0); d.say(0, "I met"); d.say(0, "I met with.")
        XCTAssertTrue(d.edit(d.view.length, 0, "A")); d.type("nneke")
        d.end(0, "I met with.")
        d.doc.endTypingRun()
        d.doc.beginSegment(1); d.say(1, "Yesterday to talk"); d.end(1, "Yesterday to talk.")
        XCTAssertEqual(d.doc.text, "I met with Anneke yesterday to talk.")
    }
    func testWordsArrivingLateGoBeforeTheTypedWord() {
        var d = Desk()
        d.doc.beginSegment(0)                    // speech heard, nothing on screen yet
        XCTAssertTrue(d.edit(0, 0, "A")); d.type("nneke")
        d.end(0, "Send it to.")
        XCTAssertEqual(d.doc.text, "Send it to Anneke")
        d.doc.endTypingRun(); d.doc.beginSegment(1); d.end(1, "And copy me.")
        XCTAssertEqual(d.doc.text, "Send it to Anneke and copy me.")
    }
    func testSpeechWhileStillTypingDoesNotSplitTheWord() {
        var d = Desk()
        d.type("Ann"); d.doc.beginSegment(0)
        XCTAssertFalse(d.edit(3, 0, "eke"))
        d.say(0, "And then")
        XCTAssertEqual(d.doc.text, "Anneke and then")
        XCTAssertFalse(d.edit(6, 0, "s"))
        XCTAssertEqual(d.doc.text, "Annekes and then")
    }
    func testPauseThenTypeKeepsOrDropsTheFullStop() {
        var d = Desk()
        d.doc.beginSegment(0); d.end(0, "This is for.")
        d.type(" Siobhan")
        XCTAssertEqual(d.doc.text, "This is for Siobhan")
        d = Desk()
        d.doc.beginSegment(0); d.end(0, "I am done.")
        d.type("Siobhan")
        XCTAssertEqual(d.doc.text, "I am done. Siobhan")
    }
    func testFixingAWordInLiveTextKeepsTheFixAndTheRest() {
        var d = Desk()
        d.doc.beginSegment(0); d.say(0, "Aneke will send the")
        XCTAssertTrue(d.edit(0, 5, "Anneke"))
        d.say(0, "Aneke will send the notes")           // ignored: the user owns this text now
        XCTAssertEqual(d.doc.text, "Anneke will send the")
        d.end(0, "Aneke will send the notes today.")
        XCTAssertEqual(d.doc.text, "Anneke will send the notes today.")
        XCTAssertEqual(d.doc.corrections.first?.heard, "Aneke will send the")
    }
    func testFixingEarlierTextDoesNotInterruptSpeech() {
        var d = Desk()
        d.doc.beginSegment(0); d.end(0, "Ask Wynn first.")
        d.doc.beginSegment(1); d.say(1, "Then we")
        XCTAssertFalse(d.edit(d.at("Wynn").location, 4, "Nguyen"))
        d.end(1, "Then we ship it.")
        XCTAssertEqual(d.doc.text, "Ask Nguyen first. Then we ship it.")
    }
    func testOnlyTheFirstKeystrokeSplitsSpeech() {
        var d = Desk()
        d.doc.beginSegment(0); d.say(0, "Aneke will send")
        XCTAssertTrue(d.edit(0, 5, "A"))
        XCTAssertFalse(d.edit(1, 0, "n"))
        d.doc.beginSegment(1)
        XCTAssertFalse(d.edit(2, 0, "neke"))
        d.end(0, "Aneke will send now.", joins: true); d.end(1, "The notes.")
        XCTAssertEqual(d.doc.text, "Anneke will send now the notes.")
    }
    func testDeletedLiveTextStaysDeleted() {
        var d = Desk()
        d.doc.beginSegment(0); d.say(0, "scratch that")
        XCTAssertTrue(d.edit(0, d.view.length, ""))
        d.end(0, "Scratch that please.")
        XCTAssertEqual(d.doc.text, "")
    }
    func testForcedSplitJoins() {
        var d = Desk()
        d.doc.beginSegment(0); d.doc.beginSegment(1); d.say(1, "And kept going")
        d.end(0, "We talked for long.", joins: true); d.end(1, "And kept going.")
        XCTAssertEqual(d.doc.text, "We talked for long and kept going.")
    }
    func testTentativeRange() {
        var d = Desk()
        d.doc.beginSegment(0); d.say(0, "one two three", stable: 2)
        XCTAssertEqual(d.doc.tentativeRanges, [NSRange(location: 8, length: 5)])
        d.end(0, "one two three")
        XCTAssertEqual(d.doc.tentativeRanges, [])
    }
    func testEmoji() {
        var d = Desk()
        d.type("😀"); d.doc.endTypingRun(); d.doc.beginSegment(0); d.say(0, "hi 😀"); d.say(0, "hi 😁 there"); d.end(0, "Hi 😁.")
        XCTAssertTrue(d.doc.text.hasPrefix("😀"))
    }

    /// Random speech, typing, fixes and deletions. Typed digits must never be lost or reordered by speech.
    func testRandomInterleaving() {
        
        let words = ["alpha", "Beta", "gamma.", "I", "with", "to.", "naïve", "ok"]
        for seed in 1...UInt64(ProcessInfo.processInfo.environment["FUZZ"] ?? "5000")! {
            var g = Seeded(state: seed)
            var d = Desk(), open: [Int] = [], next = 0, typed = 0, log = ""
            for _ in 0..<40 {
                let phrase = (0..<Int.random(in: 0...5, using: &g)).map { _ in words.randomElement(using: &g)! }.joined(separator: " ")
                switch Int.random(in: 0..<7, using: &g) {
                case 0 where open.count < 2: d.doc.beginSegment(next); open.append(next); next += 1; log += "begin "
                case 1: if let i = open.last { d.say(i, phrase, stable: Int.random(in: 0...6, using: &g)); log += "say\(i)[\(phrase)] " }
                case 2: if !open.isEmpty { log += "end\(open[0])[\(phrase)] "; d.end(open.removeFirst(), phrase, joins: Bool.random(using: &g)) }
                case 3: d.doc.endTypingRun(); log += "endrun "
                case 4, 5: d.edit(d.view.length, 0, String(typed % 10)); typed += 1; log += "type "
                default:   // edit somewhere, without touching typed digits
                    let letters = (0..<d.view.length).filter { !(48...57).contains(d.view.character(at: $0)) }
                    if let p = letters.randomElement(using: &g) { let x = Bool.random(using: &g) ? "" : "x"; d.edit(p, 1, x); log += "edit\(p)[\(x)] " }
                }
                XCTAssertEqual(d.doc.text.filter(\.isNumber), (0..<typed).map { String($0 % 10) }.joined(), log)
                var last = 0
                for s in d.doc.segments { XCTAssertGreaterThanOrEqual(s.range.location, last, "seed \(seed): \(log)"); last = s.end; XCTAssertLessThanOrEqual(s.end, d.view.length) }
                XCTAssertLessThanOrEqual(d.doc.dictationPoint, d.view.length)
                XCTAssertGreaterThanOrEqual(d.doc.dictationPoint, last, "seed \(seed): \(log)")
                if testRun!.failureCount > 0 { return }
            }
        }
    }
}

final class CorrectionsTests: XCTestCase {
    let common: (String) -> Bool = { ["when", "send", "notes", "great"].contains($0.lowercased()) }
    func testLearnsNamesOnly() {
        var c = Corrections()
        _ = c.learn(heard: "Aneke will send Wynn the notes.", kept: "Anneke will send Nguyen the great notes.", isOrdinaryWord: common)
        XCTAssertEqual(c.entries["aneke"], "Anneke")
        _ = c.learn(heard: "and when arrived", kept: "and Nguyen arrived", isOrdinaryWord: common)
        XCTAssertNil(c.entries["when"])
        XCTAssertEqual(c.apply(to: "Ask Aneke, or Aneke's team."), "Ask Anneke, or Anneke's team.")
    }
}

/// Scripted audio: the detector reads speech from the sample values, the engine reports how much audio it got.
final class SessionTests: XCTestCase {
    final class Level: VoiceDetector { func reset() {}; func probability(_ f: ArraySlice<Float>) -> Float { f.max()! > 0.5 ? 1 : 0 } }
    final class Count: SpeechEngine { func transcribe(_ s: [Float]) -> String { "n\(s.filter { $0 > 0.5 }.count / 1600)" } }
    func run(_ parts: [(Double, Float)], cuts: [Double] = []) -> [String] {
        var out: [String] = []; let e = Count(), done = expectation(description: "done")
        let s = LiveSession(live: e, final: e, vad: Level()) { if case let .final(id, t, _) = $0 { out.append("\(id):\(t)") } }
        for c in cuts { s.cut(at: Int(c * 16000)) }
        var audio: [Float] = []; for (d, v) in parts { audio += [Float](repeating: v, count: Int(d * 16000)) }
        var cuts = cuts
        for i in stride(from: 0, to: audio.count, by: 1600) {
            s.append(Array(audio[i..<min(i + 1600, audio.count)]))
            while let c = cuts.first, Double(i + 1600) >= c * 16000 { s.cut(at: Int(c * 16000)); cuts.removeFirst() }
        }
        s.stop { done.fulfill() }; wait(for: [done], timeout: 5)
        return out
    }
    func testLiveTextAppearsBeforeThePause() {
        let e = Count(), seen = expectation(description: "stable partial"); seen.assertForOverFulfill = false
        var o = LiveSession.Options(); o.interval = 0.02
        let s = LiveSession(live: e, final: e, vad: Level(), options: o) {
            if case .final = $0 { XCTFail("closed while still speaking") }
            if case let .partial(_, _, n) = $0, n == 1 { seen.fulfill() }
        }
        s.append([Float](repeating: 1, count: 16000))
        for _ in 0..<20 { Thread.sleep(forTimeInterval: 0.03); s.append([Float](repeating: 1, count: 160)) }
        for _ in 0..<5 { s.append([Float](repeating: 1, count: 512)); Thread.sleep(forTimeInterval: 0.03) }
        wait(for: [seen], timeout: 2)
    }
    func testSentenceEndComesFromTheLiveText() {
        func ends(_ t: String, _ w: String) -> Bool { LiveSession.sentenceEnds(t, within: w.split(separator: " ").map(String.init)) }
        XCTAssertTrue(ends("It is done.", "It is done. Then we"))
        XCTAssertFalse(ends("It is done.", "It is done by then"))
        XCTAssertFalse(ends("It is done.", "It is done."))
    }
    func testSilenceProducesNothing() { XCTAssertEqual(run([(5, 0)]), []) }
    func testPauseSplits() { XCTAssertEqual(run([(1, 0), (2, 1), (1.5, 0), (1, 1), (1, 0)]), ["0:n20", "1:n10"]) }
    func testShortPauseDoesNot() { XCTAssertEqual(run([(1, 0), (1, 1), (0.5, 0), (1, 1), (1, 0)]), ["0:n20"]) }
    func testTypingCuts() { XCTAssertEqual(run([(1, 0), (1, 1), (0.4, 0), (1, 1), (1, 0)], cuts: [2.2]), ["0:n10", "1:n10"]) }
    func testCutFromBeforeTheSegmentIsIgnored() {
        let e = Count(), done = expectation(description: "done"); var out: [String] = []
        let s = LiveSession(live: e, final: e, vad: Level()) { if case let .final(id, t, _) = $0 { out.append("\(id):\(t)") } }
        for i in 0..<120 { s.append([Float](repeating: i < 80 ? 0 : 1, count: 1600)); if i == 100 { s.cut(at: 1000) } }
        s.stop { done.fulfill() }; wait(for: [done], timeout: 5)
        XCTAssertEqual(out, ["0:n40"])
    }
    func testLongSpeechIsSplitWithoutLosingAudio() {
        let r = run([(1, 0), (30, 1), (1, 0)]); XCTAssertGreaterThan(r.count, 2)
        XCTAssertEqual(r.map { Int($0.split(separator: "n")[1])! }.reduce(0, +), 300, accuracy: r.count)
    }
    /// Random speech, pauses and keystrokes. No speech may be lost, repeated or crash the session.
    func testRandomSpeechAndTyping() {
        final class Length: SpeechEngine { func transcribe(_ s: [Float]) -> String { "\(s.filter { $0 > 0.5 }.count)" } }
        for seed in 1...UInt64(60) {
            var g = Seeded(state: seed), audio: [Float] = [], got = 0
            let e = Length(), done = expectation(description: "done")
            let s = LiveSession(live: e, final: e, vad: Level()) { if case let .final(_, t, _) = $0 { got += Int(t)! } }
            for _ in 0..<12 {
                audio += [Float](repeating: 0, count: 512 * Int.random(in: 1...60, using: &g))
                audio += [Float](repeating: 1, count: 512 * Int.random(in: 6...300, using: &g))
            }
            audio += [Float](repeating: 0, count: 32000)
            var i = 0
            while i < audio.count {
                let n = min(i + Int.random(in: 300...2500, using: &g), audio.count)
                s.append(Array(audio[i..<n])); i = n
                if i % 160000 < 50000 || Int.random(in: 0..<12, using: &g) == 0 { s.cut(at: i + Int.random(in: -3000...800, using: &g)) }
            }
            s.stop { done.fulfill() }; wait(for: [done], timeout: 20)
            // A keystroke in the first frames of a word can cost a little of it, never more.
            XCTAssertEqual(got, audio.filter { $0 > 0.5 }.count, accuracy: 0, "seed \(seed)")
            if testRun!.failureCount > 0 { return }
        }
    }
}
