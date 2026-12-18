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

/// An app with a text box: gets what the weaver types, and the user's keys once they are let through.
private struct Desk {
    var w = Weaver(), box = "", actions: [VoiceAction] = [], waiting: [String] = [], now = 0.0, cuts = 0
    init(_ context: String? = "", commands: [VoiceCommand] = []) {
        w.isOrdinaryWord = { ["Yesterday", "The", "And", "To", "About", "We", "For", "Who"].contains($0) }
        w.commands = commands
        box = context ?? ""; w.setContext(context)
    }
    mutating func apply(_ o: [Weaver.Output]) {
        for x in o {
            switch x {
            case let .type(t): box += t
            case let .action(a): actions.append(a); if a == .enter || a == .shiftEnter { box += "\n" }
            case .release: waiting.forEach { put($0) }; waiting = []
            }
        }
    }
    mutating func put(_ k: String) { if k == "<" { _ = box.popLast() } else { box += k } }
    mutating func tick(_ dt: Double = 0) { now += dt; apply(w.advance(to: now)) }
    mutating func begin(_ id: Int) { w.receive(.began(id: id)); tick() }
    mutating func say(_ id: Int, _ t: String, _ stable: Int) { w.receive(.partial(id: id, text: t, stableWords: stable)); tick() }
    mutating func end(_ id: Int, _ t: String, joins: Bool = false) { w.receive(.final(id: id, text: t, joinsNext: joins)); tick() }
    mutating func cut(_ before: Int) { w.receive(.cut(before: before)); tick() }
    mutating func type(_ t: String, every dt: Double = 0.1) {
        for c in t {
            tick(dt)
            let r = w.press(c == "<" ? .backspace : c == "\n" ? .enter : .text(String(c)), at: now)
            if r.hold { waiting.append(String(c)) } else { put(String(c)) }
            if r.cut { cuts += 1 }
            apply(r.output)
        }
    }
    mutating func finish() { apply(w.finish()) }
}

final class WeaverTests: XCTestCase {
    func testNameTypedInTheMiddleOfASentence() {
        var d = Desk()
        d.begin(0); d.say(0, "Hi, my name", 2); XCTAssertEqual(d.box, "Hi, my")
        d.say(0, "Hi, my name is", 4); XCTAssertEqual(d.box, "Hi, my name is")
        d.type("V"); XCTAssertEqual(d.box, "Hi, my name is", "held until the speech before it is settled")
        d.cut(1); d.end(0, "Hi, my name is.", joins: true)
        XCTAssertEqual(d.box, "Hi, my name is V")
        d.type("irat"); d.begin(1); d.say(1, "And I work", 2); XCTAssertEqual(d.box, "Hi, my name is Virat", "speech waits for typing")
        d.tick(1); d.say(1, "And I work here", 4); d.end(1, "And I work here."); d.finish()
        XCTAssertEqual(d.box, "Hi, my name is Virat and I work here."); XCTAssertEqual(d.cuts, 1)
    }
    func testWordsNotYetShownLandBeforeTheKey() {
        var d = Desk(); d.begin(0); d.type("Ann"); XCTAssertEqual(d.box, "")
        d.cut(1); XCTAssertEqual(d.box, ""); d.end(0, "Send it to.")
        XCTAssertEqual(d.box, "Send it to Ann"); d.type("eke"); XCTAssertEqual(d.box, "Send it to Anneke")
    }
    func testTypingAfterAPause() {
        var d = Desk(); d.begin(0); d.end(0, "My name is."); d.tick(3); XCTAssertEqual(d.box, "My name is")
        d.type(" Virat"); XCTAssertEqual(d.box, "My name is Virat")
    }
    func testFullStopComesWithTheNextSentenceEnterOrTheEnd() {
        var d = Desk(); d.begin(0); d.end(0, "It works."); d.begin(1); d.end(1, "The end."); XCTAssertEqual(d.box, "It works. The end")
        d.type("\n"); XCTAssertEqual(d.box, "It works. The end.\n")
        d.begin(2); d.end(2, "The next."); d.finish(); XCTAssertEqual(d.box, "It works. The end.\nThe next.")
    }
    func testKeysAreNotHeldForever() {
        var d = Desk(); d.begin(0); d.say(0, "Call the", 1); d.type("Bob"); d.tick(1.2)
        XCTAssertEqual(d.box, "Call the Bob")
        d.end(0, "Call the office."); XCTAssertEqual(d.box, "Call the Bob office")
    }
    func testPunctuationThatSettlesLate() {
        var d = Desk(); d.begin(0); d.say(0, "Yes. we", 1); XCTAssertEqual(d.box, "Yes")
        d.say(0, "Yes, we can do", 3); XCTAssertEqual(d.box, "Yes, we can"); d.end(0, "Yes, we can!"); XCTAssertEqual(d.box, "Yes, we can!")
    }
    func testCarriesOnFromWhatIsInTheBox() {
        var d = Desk("Dear Sam"); d.begin(0); d.end(0, "The plan."); d.finish(); XCTAssertEqual(d.box, "Dear Sam the plan.")
        d = Desk(nil); d.begin(0); d.end(0, "The plan."); d.finish(); XCTAssertEqual(d.box, "The plan.")
    }
    func testBackspaceTakesNoExtraSpace() {
        var d = Desk(); d.begin(0); d.end(0, "I met Anika."); d.type("<<<neke"); XCTAssertEqual(d.box, "I met Anneke")
        d.finish(); XCTAssertEqual(d.w.corrections.map(\.heard), ["I met Anika"]); XCTAssertEqual(d.w.corrections.map(\.kept), ["I met Anneke"])
    }
    func testSplitSpeechIsNotTypedTwice() {
        var d = Desk(); d.begin(0); d.say(0, "The border ruffians who were there and", 6); XCTAssertEqual(d.box, "The border ruffians who were there")
        d.end(0, "The border ruffians.", joins: true); d.begin(1); d.say(1, "Who were", 2); d.say(1, "Who were there and then left", 5)
        XCTAssertEqual(d.box, "The border ruffians who were there and then")
        d = Desk(); d.begin(0); d.say(0, "Where the wave is for", 4); d.end(0, "Where the waves.", joins: true); d.begin(1); d.end(1, "For an hour.")
        XCTAssertEqual(d.box, "Where the wave is for an hour")
    }
    func testClosingQuoteWaitsForTheEnd() {
        var d = Desk(); d.begin(0); d.say(0, "\"You believe.\"", 2); d.say(0, "\"You believe in me.\"", 4); d.end(0, "\"You believe in me.\""); d.finish()
        XCTAssertEqual(d.box, "\"You believe in me.\"")
    }
    func testFindsItsPlaceInRevisedText() {
        func rest(_ typed: String, _ full: String) -> String { let f = Weaver.split(full); return f[Weaver.resume(after: Weaver.split(typed), in: f)...].joined(separator: " ") }
        XCTAssertEqual(rest("those who were", "those who was there and those who were"), "there and those who were")
        XCTAssertEqual(rest("we met Anika", "we met Annika today"), "today")
        XCTAssertEqual(rest("we met", "well we met today"), "today")
        XCTAssertEqual(rest("the wave is", "the waves"), "")
    }
    func testJapaneseHasNoSpaces() {
        var d = Desk(); d.begin(0); d.end(0, "今日は。"); d.begin(1); d.end(1, "元気です。"); XCTAssertEqual(d.box, "今日は。元気です。")
    }
    func testPendingTextAndQuickResumeAfterTypingName() {
        var d = Desk()
        d.begin(0); d.say(0, "My name is", 2)
        XCTAssertEqual(d.box, "My name")
        XCTAssertEqual(d.w.pendingText, "is")
        d.type("V"); d.cut(1); d.end(0, "My name is.", joins: false)
        XCTAssertEqual(d.box, "My name is V")
        XCTAssertEqual(d.w.pendingText, "")
        XCTAssertTrue(d.w.isTyping)
        d.type("irat")
        d.begin(1); d.say(1, "And I work", 2)
        XCTAssertEqual(d.box, "My name is Virat", "speech waits while typing")
        XCTAssertEqual(d.w.pendingText, "And I work")
        d.tick(0.46)
        XCTAssertFalse(d.w.isTyping)
        XCTAssertEqual(d.box, "My name is Virat and I")
        XCTAssertEqual(d.w.pendingText, "work")

        // Typing a word with a trailing space lets speech resume even faster (0.2 s).
        var d2 = Desk()
        d2.begin(0); d2.end(0, "My name is."); d2.type("Virat ")
        d2.begin(1); d2.say(1, "And I work", 3)
        XCTAssertEqual(d2.box, "My name is Virat ")
        d2.tick(0.21)
        XCTAssertEqual(d2.box, "My name is Virat and I work")
    }
    /// Whatever the timing: typed keys stay in order and unbroken, spoken words stay in order, none lost or repeated.
    func testRandomInterleaving() {
        for seed in 1...UInt64(ProcessInfo.processInfo.environment["FUZZ"] ?? "5000")! {
            var g = Seeded(state: seed), d = Desk(), typed = 0, word = 0, log = ""
            struct Open { let id: Int; var words: [String] }
            var open: Open?, closing: [Open] = [], next = 0, asked = false, runs: [String] = []
            func text(_ o: Open) -> String { o.words.joined(separator: " ") }
            for _ in 0..<60 {
                switch Int.random(in: 0..<8, using: &g) {
                case 0 where open == nil: d.begin(next); open = Open(id: next, words: []); next += 1; log += "begin "
                case 1, 2:
                    guard open != nil else { break }
                    for _ in 0..<Int.random(in: 0...3, using: &g) { open!.words.append("w\(Self.letters(word))"); word += 1 }
                    let n = Int.random(in: 0...open!.words.count, using: &g)
                    log += "say\(open!.id)/\(n) "; d.say(open!.id, text(open!), n)
                case 3: if let o = open { closing.append(o); open = nil; log += "close " }
                case 4: if !closing.isEmpty { let o = closing.removeFirst(); log += "final\(o.id) "; d.end(o.id, text(o) + (o.words.isEmpty ? "" : "."), joins: Bool.random(using: &g)) }
                case 5: d.tick(Double.random(in: 0...1, using: &g)); log += "wait "
                case 6:
                    var run = ""
                    for _ in 0..<Int.random(in: 1...4, using: &g) { run += String(typed % 10); typed += 1 }
                    let c = d.cuts; d.type(run); runs.append(run); log += "type\(run) "
                    if d.cuts > c { asked = true }
                default:
                    if asked { asked = false; if let o = open { closing.append(o); open = nil }; d.cut(next); log += "cut " }
                }
            }
            if let o = open { closing.append(o) }
            for o in closing { d.end(o.id, text(o)) }
            d.finish()
            XCTAssertEqual(d.box.filter(\.isNumber), (0..<typed).map { String($0 % 10) }.joined(), "seed \(seed): \(log)")
            XCTAssertEqual(d.box.filter { $0.isLetter || $0 == "w" }, (0..<word).map { "w" + Self.letters($0) }.joined(), "seed \(seed): \(log)\n\(d.box)")
            for r in runs { XCTAssertTrue(d.box.contains(r), "seed \(seed): \(r) was split: \(d.box)") }
            XCTAssertTrue(d.waiting.isEmpty)
            if testRun!.failureCount > 0 { return }
        }
    }
    static func letters(_ n: Int) -> String { String(n).map { String(UnicodeScalar(UInt8(97 + $0.wholeNumberValue!))) }.joined() }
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

    func testMultiWordReplacementsAndPossessives() {
        var c = Corrections()
        c.set("anti gravity", to: "Antigravity")
        c.set("for it", to: "Virat")
        XCTAssertEqual(
            c.apply(to: "I work on anti gravity, and anti gravity's team knows for it."),
            "I work on Antigravity, and Antigravity's team knows Virat."
        )
        // Does not match across a sentence boundary.
        XCTAssertEqual(c.apply(to: "We are anti. Gravity works."), "We are anti. Gravity works.")
    }

    func testWeaverHoldsBackMultiWordCorrectionPrefix() {
        var d = Desk()
        d.w.wordCorrections.set("anti gravity", to: "Antigravity")
        d.begin(0)
        d.say(0, "Working on anti", 3)
        XCTAssertEqual(d.box, "Working on", "prefix of multi-word correction should wait")
        d.say(0, "Working on anti gravity", 4)
        XCTAssertEqual(d.box, "Working on Antigravity")
        d.end(0, "Working on anti gravity.")
        d.finish()
        XCTAssertEqual(d.box, "Working on Antigravity.")

        var d2 = Desk()
        d2.w.wordCorrections.set("anti gravity", to: "Antigravity")
        d2.begin(0)
        d2.say(0, "Working on anti", 3)
        XCTAssertEqual(d2.box, "Working on")
        d2.say(0, "Working on anti matter", 4)
        XCTAssertEqual(d2.box, "Working on anti matter")
    }
}

final class VoiceCommandsTests: XCTestCase {
    func testOkaySendHoldsPrefixAndTriggersEnterWithoutLeakingWords() {
        var d = Desk(commands: VoiceCommand.defaults)
        d.begin(0)
        d.say(0, "My name is Virat okay", 5)
        XCTAssertEqual(d.box, "My name is Virat", "trigger prefix 'okay' must be held back")
        XCTAssertEqual(d.actions, [])
        d.say(0, "My name is Virat okay send", 6)
        XCTAssertEqual(d.box, "My name is Virat\n")
        XCTAssertEqual(d.actions, [.enter])
        // Final pass arriving later must not duplicate the action or type the trigger phrase.
        d.end(0, "My name is Virat, OK, send.")
        d.finish()
        XCTAssertEqual(d.box, "My name is Virat\n")
        XCTAssertEqual(d.actions, [.enter])
        XCTAssertEqual(d.w.spoken, "My name is Virat")
    }

    func testTriggerPrefixTypesNormallyWhenNotCompleted() {
        var d = Desk(commands: VoiceCommand.defaults)
        d.begin(0)
        d.say(0, "Sounds good, okay", 3)
        XCTAssertEqual(d.box, "Sounds good")
        d.say(0, "Sounds good, okay let's go", 5)
        XCTAssertEqual(d.box, "Sounds good, okay let's go")
        XCTAssertEqual(d.actions, [])

        // Ending a segment on just "okay" still emits it.
        var d2 = Desk(commands: VoiceCommand.defaults)
        d2.begin(0); d2.say(0, "Sounds good, okay", 3); d2.end(0, "Sounds good, okay."); d2.finish()
        XCTAssertEqual(d2.box, "Sounds good, okay.")
        XCTAssertEqual(d2.actions, [])
    }

    func testPunctuationAndFullStopBeforeOkaySend() {
        // Comma before "OK, send" is dropped; question mark is kept.
        var d = Desk(commands: VoiceCommand.defaults)
        d.begin(0); d.end(0, "I'm on my way, OK, send."); d.finish()
        XCTAssertEqual(d.box, "I'm on my way\n")
        XCTAssertEqual(d.actions, [.enter])

        var d2 = Desk(commands: VoiceCommand.defaults)
        d2.begin(0); d2.end(0, "Are you free? Okay send."); d2.finish()
        XCTAssertEqual(d2.box, "Are you free?\n")
        XCTAssertEqual(d2.actions, [.enter])

        // Held-back full stop from a previous segment flushes before Return.
        var d3 = Desk(commands: VoiceCommand.defaults)
        d3.begin(0); d3.end(0, "On my way.")
        d3.begin(1); d3.end(1, "Okay send."); d3.finish()
        XCTAssertEqual(d3.box, "On my way.\n")
        XCTAssertEqual(d3.actions, [.enter])
    }

    func testSpeechContinuingAfterCommandStartsNewSentence() {
        var d = Desk(commands: VoiceCommand.defaults)
        d.begin(0); d.end(0, "Hello okay send next message."); d.finish()
        XCTAssertEqual(d.box, "Hello\nNext message.")
        XCTAssertEqual(d.actions, [.enter])
    }

    func testLongestMatchingCommandWins() {
        let cmds = [
            VoiceCommand(phrase: "okay send", action: .enter),
            VoiceCommand(phrase: "okay send now", action: .commandEnter),
        ]
        var d = Desk(commands: cmds)
        d.begin(0)
        d.say(0, "Hello okay send", 3)
        XCTAssertEqual(d.box, "Hello", "shorter command waits while it could extend to a longer one")
        XCTAssertEqual(d.actions, [])
        d.say(0, "Hello okay send now", 4)
        XCTAssertEqual(d.actions, [.commandEnter])

        var d2 = Desk(commands: cmds)
        d2.begin(0); d2.say(0, "Hello okay send", 3); d2.end(0, "Hello okay send."); d2.finish()
        XCTAssertEqual(d2.actions, [.enter])
    }

    func testStopDictationCommand() {
        var d = Desk(commands: VoiceCommand.defaults)
        d.begin(0); d.end(0, "See you soon, okay stop."); d.finish()
        XCTAssertEqual(d.box, "See you soon")
        XCTAssertEqual(d.actions, [.stopDictation])
    }
}

final class TextStyleTests: XCTestCase {
    func testDisablePeriodsStripsSentencePeriodsButKeepsDecimalsAndQuestions() {
        var d = Desk()
        d.w.style = TextStyle(allowPeriods: false, allowEllipses: true, informal: false, stripFillers: false)
        d.begin(0); d.say(0, "Version 0.5 works.", 3); d.end(0, "Version 0.5 works.")
        d.begin(1); d.end(1, "Are you sure? Yes.")
        d.finish()
        XCTAssertEqual(d.box, "Version 0.5 works Are you sure? Yes")
    }

    func testDisableEllipsesStripsUnicodeAndAsciiEllipses() {
        var d = Desk()
        d.w.style = TextStyle(allowPeriods: true, allowEllipses: false, informal: false, stripFillers: false)
        d.begin(0); d.say(0, "Well... I think…", 3); d.end(0, "Well... I think… ... wait...what.")
        d.finish()
        XCTAssertEqual(d.box, "Well I think wait what.")
    }

    func testInformalModeReducesCapsAndPunctuationKeepsQuestionsAndEndPeriods() {
        var d = Desk()
        d.w.isOrdinaryWord = { ["Hey", "Sounds", "The", "Are", "We", "Check"].contains($0) }
        d.w.wordCorrections.set("virut", to: "Virat")
        d.w.style = TextStyle(allowPeriods: true, allowEllipses: true, informal: true, stripFillers: true)
        d.begin(0)
        d.end(0, "Um, Hey, sounds good! I'll check the API with Virut. Are you free?")
        d.finish()
        XCTAssertEqual(d.box, "hey sounds good I'll check the API with Virat. are you free?")

        // Informal mode with auto periods turned off removes all sentence periods too.
        var d2 = Desk()
        d2.w.isOrdinaryWord = { ["Hey", "Are"].contains($0) }
        d2.w.style = TextStyle(allowPeriods: false, allowEllipses: false, informal: true, stripFillers: true)
        d2.begin(0); d2.end(0, "Hey, sounds good. Are you free?"); d2.finish()
        XCTAssertEqual(d2.box, "hey sounds good are you free?")
    }

    func testStripFillersAcrossLivePassesAndPreservesRealWords() {
        var d = Desk()
        d.w.style = TextStyle(allowPeriods: true, allowEllipses: false, informal: false, stripFillers: true)
        d.begin(0)
        d.say(0, "Um,", 1)
        XCTAssertEqual(d.box, "")
        d.say(0, "Um, we think, uh, ah,", 5)
        XCTAssertEqual(d.box, "We think")
        d.end(0, "Um, we think, uh, ah, yes.")
        d.finish()
        XCTAssertEqual(d.box, "We think yes.")

        // Measurements ("5 mm") and uppercase acronyms ("ER") are preserved.
        var d2 = Desk()
        d2.w.style = TextStyle(allowPeriods: true, allowEllipses: false, informal: false, stripFillers: true)
        d2.begin(0); d2.end(0, "Send 5 mm to ER, hmm, erm, now."); d2.finish()
        XCTAssertEqual(d2.box, "Send 5 mm to ER now.")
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
    func testCutRightAfterWordDoesNotStealLastWord() {
        // Brief gap (0.25 s) before a short last word (0.15 s), then a keystroke 0.05 s later:
        // cutting must keep the last word before the keystroke rather than jumping back into the earlier gap.
        let r = run([(0.5, 0), (0.4, 1), (0.25, 0), (0.15, 1), (0.05, 0), (0.5, 0)], cuts: [1.35])
        XCTAssertEqual(r.count, 1, "last word must not be split into a trailing segment: \(r)")
        XCTAssertEqual(r[0], "0:n5")
    }
    func testCutReusesLivePassWhenAlreadySilent() {
        final class Spy: SpeechEngine {
            var calls = 0
            func transcribe(_ s: [Float]) -> String { calls += 1; return "hello world" }
        }
        let spy = Spy(), liveDone = expectation(description: "live"), finalDone = expectation(description: "final")
        var o = LiveSession.Options(); o.interval = 0.02; o.tail = 0.3
        var finals: [String] = []
        let s = LiveSession(live: spy, final: spy, vad: Level(), options: o) {
            if case .partial = $0 { liveDone.fulfill() }
            if case let .final(_, t, _) = $0 { finals.append(t); finalDone.fulfill() }
        }
        liveDone.assertForOverFulfill = false
        // 0.5 s speech followed by 0.25 s silence -> live pass covers all speech + >100 ms trailing silence.
        s.append([Float](repeating: 1, count: 8000) + [Float](repeating: 0, count: 4000))
        wait(for: [liveDone], timeout: 2)
        let beforeCut = spy.calls
        s.cut(at: 12000)
        wait(for: [finalDone], timeout: 2)
        XCTAssertEqual(finals, ["hello world"])
        XCTAssertEqual(spy.calls, beforeCut, "should reuse the completed live pass instead of re-transcribing")
    }
    func testTimedWordSettling() {
        final class TimedMock: SpeechEngine, SpeechEngineTiming {
            func transcribe(_ s: [Float]) -> String { "one two three" }
            func transcribeTimed(_ s: [Float]) -> (text: String, ends: [Double]?) {
                ("one two three", [0.25, 0.55, 0.95])
            }
        }
        let e = TimedMock(), settled = expectation(description: "settled")
        settled.assertForOverFulfill = false
        var o = LiveSession.Options(); o.interval = 0.02; o.settle = 0.25; o.agree = true
        var maxStable = 0
        let s = LiveSession(live: e, final: e, vad: Level(), options: o) {
            if case let .partial(_, _, k) = $0 {
                maxStable = max(maxStable, k)
                if k == 2 { settled.fulfill() }
            }
        }
        // 1.0 s clip (0.25 s pre-roll doesn't apply at 0): done = 1.0 - 0.25 = 0.75 -> first 2 words (0.25, 0.55) settle, 3rd (0.95) does not.
        s.append([Float](repeating: 1, count: 16000))
        for _ in 0..<10 { Thread.sleep(forTimeInterval: 0.03); s.append([Float](repeating: 1, count: 160)) }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(maxStable, 2)
    }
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
