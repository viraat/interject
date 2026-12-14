import AppKit
import InterjectCore

/// One dictation at a time: opens the box, listens, and puts the result in the app that was in front.
@MainActor final class Dictation {
    enum State { case idle, starting, listening, finishing }
    private(set) var state = State.idle { didSet { onState?(state) } }
    var onState: ((State) -> Void)?
    private(set) var last = ""

    private let prefs = Preferences.shared, panel = DictationPanel()
    private var capture: AudioSource = AudioCapture()
    private var engines: [String: CohereEngine] = [:]
    private var session: LiveSession?, target: NSRunningApplication?
    private var generation = 0   // drops late events from a dictation that was discarded
    private var ordinary: [String: Bool] = [:]

    init() {
#if DEBUG
        if Demo.isOn { capture = Demo.source; DispatchQueue.main.async { [self] in Demo.run(self, panel) } }
#endif
        panel.onFinish = { [weak self] in self?.finish() }
        panel.onDiscard = { [weak self] in self?.discard() }
        panel.onCut = { [weak self] t in guard let self, let session else { return }; session.cut(at: capture.sampleIndex(at: t)) }
        capture.onError = { [weak self] m in self?.panel.show(status: m, color: .systemOrange) }
    }

    func toggle() {
        switch state {
        case .idle: Task { await start() }
        case .listening: finish()
        case .starting, .finishing: break
        }
    }

    /// Loads the models for the current mode and lets go of the others. The first load compiles GPU code.
    func prepare() async throws {
        let need = Set([prefs.mode.live, prefs.mode.final])
        engines = engines.filter { need.contains($0.key) }
        for name in need.sorted(by: >) where engines[name] == nil {
            let folder = Preferences.models.appending(path: name)
            engines[name] = try await Task.detached(priority: .userInitiated) { try CohereEngine(folder: folder) }.value
        }
    }

    private func start() async {
        state = .starting
        generation += 1
        let g = generation, front = NSWorkspace.shared.frontmostApplication
        target = front == .current ? nil : front
        var doc = TranscriptDocument()
        let words = prefs.corrections
        doc.correct = { words.apply(to: $0) }
        doc.isOrdinaryWord = { [weak self] w in MainActor.assumeIsolated { self?.isOrdinary(w) ?? false } }
        panel.begin(doc, hint: "\(prefs.hotKey.display) to insert · esc to discard")
        panel.show(status: "Getting ready…", color: .systemGray)
        do {
            guard prefs.isInstalled(prefs.mode) else { throw Problem("The speech models are not installed. Run scripts/setup-models.sh.") }
            var allowed = capture is AudioCapture == false
            if !allowed { allowed = await AudioCapture.requestPermission() }
            guard allowed else { throw Problem("Allow the microphone in System Settings › Privacy & Security.") }
            try await prepare()
            guard g == generation else { return }
            let live = engines[prefs.mode.live]!, final = engines[prefs.mode.final]!
            for e in [live, final] { e.language = prefs.language; e.clean = prefs.removeFillers }
            let vad = try SileroDetector(url: Bundle.main.url(forResource: "silero-vad", withExtension: "mlmodelc")!)
            let s = LiveSession(live: live, final: final, vad: vad) { [weak self] e in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(e, g) } }
            }
            session = s
            capture.onSamples = { s.append($0) }
            try capture.start()
            state = .listening
            panel.show(status: "Listening", color: .systemGreen)
        } catch {
            guard g == generation else { return }
            session = nil
            state = .idle
            panel.show(status: error.localizedDescription, color: .systemOrange)
        }
    }

    private func receive(_ e: LiveSession.Event, _ g: Int) {
        guard g == generation else { return }
        switch e {
        case let .speaking(on): if state == .listening { panel.show(status: "Listening", color: on ? .systemRed : .systemGreen) }
        case let .failed(m): panel.show(status: m, color: .systemOrange)
        default: panel.receive(e)
        }
    }

    func finish() {
        guard state == .listening, let session else { return }
        state = .finishing
        panel.show(status: "Finishing…", color: .systemGray)
        capture.stop()
        let g = generation
        session.stop { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, g == self.generation { self.deliver() } } }
        }
    }

    private func deliver() {
        panel.freeze()
        session = nil
        learn()
        let text = panel.document.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { panel.orderOut(nil); state = .idle; return }
        last = text
        panel.orderOut(nil)
#if DEBUG
        if Demo.isOn { print("RESULT: \(text)\nLEARNED: \(prefs.corrections.entries)"); exit(0) }
#endif
        Task {
            if await !Paster.paste(text, into: target) {
                Paster.copy(text)
                panel.orderFront(nil)
                panel.show(status: Paster.isTrusted ? "Copied. Press ⌘V where you want it." : "Copied. To insert automatically, allow Interject under Accessibility.", color: .systemOrange)
                if !Paster.isTrusted { Paster.requestTrust() }
            }
            state = .idle
        }
    }

    func discard() {
        if state == .finishing { return }
        generation += 1
        capture.stop()
        session?.stop {}
        session = nil
        let text = panel.document.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { last = text }
        panel.orderOut(nil)
        state = .idle
    }

    private func learn() {
        var c = prefs.corrections
        for x in panel.document.corrections { _ = c.learn(heard: x.heard, kept: x.kept, isOrdinaryWord: isOrdinary) }
        if c != prefs.corrections { prefs.corrections = c }
    }

    private func isOrdinary(_ word: String) -> Bool {
        let w = word.lowercased()
        if let known = ordinary[w] { return known }
        let r = NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: prefs.language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        ordinary[w] = r.length == 0
        return r.length == 0
    }

    private struct Problem: LocalizedError { let errorDescription: String?; init(_ m: String) { errorDescription = m } }
}
