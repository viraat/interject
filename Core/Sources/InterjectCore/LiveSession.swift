import Foundation

/// Turns a live audio stream into segments of text.
///
/// The model is not a streaming one, so an open segment is transcribed again from its start every `interval`. Words
/// that two passes in a row agree on are reported as stable. A segment closes at a pause, when the user types
/// (`cut`), or when it gets long, and is then transcribed once more by the final engine.
public final class LiveSession {
    public struct Options {
        public var interval = 0.3          // seconds between live passes
        public var pause = 0.8             // silence that closes a segment
        public var maxLength = 12.0        // seconds before a segment is split
        public var tail = 0.0              // live passes carry on this long after speech stops, to settle the last words
        /// With word times, a word is settled once it ended this long before the audio did. 0 uses agreement alone.
        public var settle = 0.0
        public var agree = true            // with word times, also wait for two passes to agree
        public init() {}
    }
    public enum Event {
        case began(id: Int)
        case partial(id: Int, text: String, stableWords: Int)
        case final(id: Int, text: String, joinsNext: Bool)
        case cut(before: Int)              // answers `cut(at:)`: segments numbered below this were spoken before it
        case speaking(Bool)
        case failed(String)
    }
    static let rate = 16000, frame = 512

    private struct Open {
        let id: Int; let start: Int; var lastSpeech: Int
        var words: [String] = []; var lastText = ""; var hasPass = false
        var stable = 0; var passEnd = 0
    }
    private struct Promoted { let id: Int; let joins: Bool; let words: [String] }

    private let options: Options
    private let vad: VoiceDetector
    private let live: SpeechEngine, final: SpeechEngine
    private let emit: (Event) -> Void
    private let state = DispatchQueue(label: "dictation.session", qos: .userInteractive)
    private let liveQueue: DispatchQueue, finalQueue: DispatchQueue

    private var samples: [Float] = []      // audio from `base` on
    private var base = 0
    private var probs: [Float] = []        // one per frame since 0
    private var open: Open?
    private var nextID = 0
    private var floor = 0                  // audio before this already belongs to a closed segment
    private var run = 0                    // consecutive speech frames while closed
    private var pendingCut: Int?
    private var busy = false
    private var inFlight: (id: Int, end: Int)?
    private var promoted: Promoted?
    private var lastPass = -Double.infinity   // system uptime
    private var finals = 0                 // final passes not yet delivered
    private var stopped = false
    private var drained: (() -> Void)?

    /// `emit` is called on a private queue, in order.
    public init(live: SpeechEngine, final: SpeechEngine, vad: VoiceDetector, options: Options = .init(), emit: @escaping (Event) -> Void) {
        self.live = live; self.final = final; self.vad = vad; self.options = options; self.emit = emit
        liveQueue = DispatchQueue(label: "dictation.live", qos: .userInteractive)
        finalQueue = live === final ? liveQueue : DispatchQueue(label: "dictation.final", qos: .userInitiated)
    }

    private var end: Int { base + samples.count }
    private var vadEnd: Int { probs.count * Self.frame }

    public func append(_ new: [Float]) {
        state.async { [self] in
            guard !stopped else { return }
            samples += new
            while (probs.count + 1) * Self.frame <= end { step() }
            if let c = pendingCut, canApplyCut(c) { applyCut(c) }
            if pendingCut == nil { schedule() }
            trim()
        }
    }

    /// The user typed at this sample: speech up to here belongs before what they typed. Answered with `.cut`.
    public func cut(at sample: Int) {
        state.async { [self] in
            if open == nil || stopped {
                emit(.cut(before: nextID))
            } else if pendingCut == nil {
                pendingCut = sample
                if canApplyCut(sample) { applyCut(sample) }
            }
        }
    }

    private func canApplyCut(_ at: Int) -> Bool {
        guard let o = open else { return true }
        // If speech already paused before the keystroke (at least one silent frame after lastSpeech), cut immediately once audio has reached it.
        if o.lastSpeech < at, vadEnd > o.lastSpeech { return end >= at }
        // Otherwise wait just one VAD frame past the keystroke so we never delay keys for a full 100 ms tap.
        return vadEnd >= at + Self.frame
    }

    /// Closes the last segment and calls back once every final text has been delivered.
    public func stop(_ done: @escaping () -> Void) {
        state.async { [self] in
            if let o = open { close(at: end, o, joins: false) }
            if pendingCut != nil { pendingCut = nil; emit(.cut(before: nextID)) }
            stopped = true
            if finals == 0 { done() } else { drained = done }
        }
    }

    private func step() {
        let at = probs.count * Self.frame
        let i = at - base
        let p: Float
        do { p = try vad.probability(samples[i..<(i + Self.frame)]) } catch { p = 0; emit(.failed("Voice detection failed: \(error.localizedDescription)")) }
        probs.append(p)
        let now = at + Self.frame
        guard var o = open else {
            run = p > 0.5 ? run + 1 : 0
            if run >= 3 { begin(at: max(floor, now - run * Self.frame - Self.rate / 4), speech: now); emit(.speaking(true)) }
            return
        }
        if p > 0.35 { o.lastSpeech = now }
        open = o
        if Double(now - o.lastSpeech) >= options.pause * Double(Self.rate) {
            close(at: min(now, o.lastSpeech + Self.rate * 3 / 10), o, joins: false)
            emit(.speaking(false))
        } else if Double(now - o.start) >= options.maxLength * Double(Self.rate) {
            let (c, _) = quietest(from: now - Self.rate * 5, to: now - Self.rate / 2)
            close(at: c, o, joins: true)
            begin(at: c, speech: now)
        }
    }

    private func begin(at start: Int, speech: Int) {
        open = Open(id: nextID, start: start, lastSpeech: speech)
        nextID += 1; run = 0
        emit(.began(id: open!.id))
    }

    private func close(at stop: Int, _ o: Open, joins: Bool) {
        open = nil; run = 0
        let stop = min(max(stop, o.start), end)
        floor = stop
        let trailing = Self.rate / 10
        // If the same engine already transcribed all speech in this clip (plus 100 ms of silence) without going past `stop`, reuse it.
        if live === final, o.hasPass, o.passEnd <= stop, o.lastSpeech + trailing <= o.passEnd {
            let text = o.lastText, words = o.words
            let joinsNext = joins && !Self.sentenceEnds(text, within: words)
            if finals == 0 {
                emit(.final(id: o.id, text: text, joinsNext: joinsNext))
            } else {
                finals += 1
                finalQueue.async { [self] in
                    state.async { [self] in
                        emit(.final(id: o.id, text: text, joinsNext: joinsNext))
                        finals -= 1
                        if finals == 0, let d = drained { drained = nil; d() }
                    }
                }
            }
            return
        }
        // If an in-flight live pass already spans all speech in this clip without going past `stop`, promote it to final instead of running twice.
        if live === final, busy, let f = inFlight, f.id == o.id, f.end <= stop, o.lastSpeech + trailing <= f.end, promoted == nil {
            promoted = Promoted(id: o.id, joins: joins, words: o.words)
            finals += 1
            return
        }
        let audio = Array(samples[(o.start - base)..<(stop - base)])
        finals += 1
        finalQueue.async { [self] in
            var text = "", error: String?
            do { text = try final.transcribe(audio) } catch let e { text = o.words.joined(separator: " "); error = e.localizedDescription }
            state.async { [self] in
                if let error { emit(.failed("Transcription failed: \(error)")) }
                emit(.final(id: o.id, text: text, joinsNext: joins && !Self.sentenceEnds(text, within: o.words)))
                finals -= 1
                if finals == 0, let d = drained { drained = nil; d() }
            }
        }
    }

    /// Whether the live text, which ran on past a split, had a sentence end where `text` stops.
    static func sentenceEnds(_ text: String, within words: [String]) -> Bool {
        let t = text.split(separator: " ").suffix(2).map { Weaver.key(String($0)) }
        guard !t.isEmpty, words.count > t.count else { return false }
        // The last word is skipped: the model ends nearly every clip with a full stop.
        for i in stride(from: words.count - 2, through: t.count - 1, by: -1)
            where words[(i - t.count + 1)...i].map(Weaver.key) == t { return ".?!".contains(words[i].last!) }
        return false
    }

    private func applyCut(_ at: Int) {
        pendingCut = nil
        guard let o = open, at > o.start else { return emit(.cut(before: open?.id ?? nextID)) }   // typed before this speech began
        let c: Int
        if o.lastSpeech < at, vadEnd > o.lastSpeech {
            // Speech already paused before the keystroke: keep everything spoken before it, never jumping back over the last word.
            c = min(vadEnd, max(at, o.lastSpeech + Self.frame * 2))
        } else {
            // Still speaking through the keystroke: snap to a brief dip right around the key without stealing earlier words.
            (c, _) = quietest(from: max(o.start, at - Self.rate / 10), to: min(vadEnd, at + Self.frame))
        }
        let talking = o.lastSpeech >= c   // in a pause, the split falls strictly after the last speech
        close(at: c, o, joins: talking)
        emit(.cut(before: nextID))
        if talking { begin(at: c, speech: o.lastSpeech) } else { emit(.speaking(false)) }
    }

    /// The middle of the longest, quietest stretch, and its length in frames.
    private func quietest(from a: Int, to b: Int) -> (sample: Int, frames: Int) {
        let lo = max(0, a / Self.frame), hi = min(probs.count, b / Self.frame)
        guard lo < hi else { return (max(a, b), 0) }
        var best = (start: lo, count: 0), i = lo
        while i < hi {
            var j = i
            while j < hi, probs[j] < 0.35 { j += 1 }
            if j - i >= best.count, j > i { best = (i, j - i) }
            i = max(j, i + 1)
        }
        if best.count == 0 { best = ((lo..<hi).min { probs[$0] < probs[$1] }!, 1) }
        return (min(max((best.start * 2 + best.count) * Self.frame / 2, a), b), best.count)
    }

    private func schedule() {
        guard !busy, let o = open, Double(o.lastSpeech) + options.tail * Double(Self.rate) > Double(o.passEnd), vadEnd - o.start >= Self.rate * 3 / 8 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= lastPass + options.interval else { return }   // audio arrives many times a second, so this is checked again soon
        let upTo = vadEnd, audio = Array(samples[(o.start - base)..<(upTo - base)])
        busy = true; inFlight = (o.id, upTo); lastPass = now
        liveQueue.async { [self] in
            let timed = options.settle > 0 ? live as? SpeechEngineTiming : nil
            let r = timed.flatMap { try? $0.transcribeTimed(audio) } ?? (try? live.transcribe(audio)).map { ($0, nil) }
            state.async { [self] in
                busy = false; inFlight = nil
                if let p = promoted, p.id == o.id {
                    promoted = nil
                    let text = r?.0 ?? p.words.joined(separator: " ")
                    emit(.final(id: p.id, text: text, joinsNext: p.joins && !Self.sentenceEnds(text, within: p.words)))
                    finals -= 1
                    if finals == 0, let d = drained { drained = nil; d() }
                    return
                }
                guard let (text, ends) = r, var now = open, now.id == o.id else { return }
                let w = text.split(separator: " ").map(String.init)
                var k = 0
                while k < w.count, k < now.words.count, Weaver.key(w[k]) == Weaver.key(now.words[k]) { k += 1 }
                if let ends, ends.count == w.count {
                    let done = Double(audio.count) / Double(Self.rate) - options.settle
                    let ended = ends.prefix { $0 <= done }.count
                    k = options.agree ? min(k, ended) : ended
                }
                now.stable = min(max(now.stable, k), w.count); now.words = w; now.lastText = text; now.hasPass = true; now.passEnd = upTo
                open = now
                emit(.partial(id: o.id, text: text, stableWords: now.stable))
            }
        }
    }

    private func trim() {
        let keep = min(open?.start ?? end, max(floor, end - Self.rate)), vadAt = probs.count * Self.frame
        let drop = min(keep, vadAt) - base
        if drop > Self.rate * 5 { samples.removeFirst(drop); base += drop }
    }
}
