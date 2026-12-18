import AppKit
import Combine
import InterjectCore

/// One dictation at a time: listens, and types into the app in front as words settle.
@MainActor final class Dictation: ObservableObject {
    struct LearnedItem: Identifiable, Equatable {
        let id = UUID()
        let heard: String
        let kept: String
    }

    enum State { case idle, starting, listening, finishing }
    @Published private(set) var state = State.idle { didSet { onChange?(); showIndicator() } }
    /// Something the user should know, shown in the popover and as a warning icon.
    @Published private(set) var notice: String? { didSet { if notice != oldValue { onChange?(); showIndicator() } } }
    let indicator = Indicator()
    var onChange: (() -> Void)?
    @Published private(set) var last = ""
    @Published private(set) var audioLevel: Float = 0
    /// Replacements automatically learned from backspace edits in the most recent dictation.
    @Published private(set) var recentlyLearned: [LearnedItem] = []
    /// While our own popover or menu is open, typed words would go to it.
    var isMenuOpen = false
    let typist = Typist()

    private let prefs = Preferences.shared
    private var capture: AudioSource = AudioCapture()
    private var engine: (folder: String, value: CohereEngine)?
    private var session: LiveSession?, weaver = Weaver(), timer: Timer?
    private var place = Typist.Place(canType: true), placeRead = 0.0, settled = 0.0
    private var generation = 0   // drops late events from an earlier dictation
    private var ordinary: [String: Bool] = [:]
    private static let noBox = "Click in a text box to continue"
    private static let passwordBox = "Password field — dictation paused"
    private var askedForTrust = false
    private let warmQueue = DispatchQueue(label: "Interject.Warm", qos: .utility)
    private var lastWarm = 0.0

    /// The floating pill: shown while starting, listening, and finishing, with live preview or any warning.
    func showIndicator() {
        guard prefs.showIndicator, state != .idle else { return indicator.hide() }
        switch state {
        case .idle: indicator.hide()
        case .starting: indicator.show(.starting)
        case .finishing: indicator.show(.finishing)
        case .listening:
            if let notice { indicator.show(.warning(notice)) }
            else { indicator.show(.listening(preview: weaver.pendingText, typing: weaver.isTyping || weaver.isHolding)) }
        }
    }
    private let startSound = NSSound(named: "Tink"), stopSound = NSSound(named: "Pop")

    private func play(_ s: NSSound?) {
        guard prefs.playSounds, let s else { return }
        s.stop(); s.volume = 0.35; s.play()
    }

    init() {
#if DEBUG
        if Demo.isOn { capture = Demo.source; DispatchQueue.main.async { [self] in Demo.run(self) } }
#endif
        capture.onError = { [weak self] m in self?.notice = m }
        typist.passes = { [weak self] e in self?.isShortcut(e) ?? false }
        typist.onKey = { [weak self] k, t in self?.key(k, t) ?? false }
        indicator.onStop = { [weak self] in self?.finish() }
    }

    func toggle() {
        switch state {
        case .idle: Task { await start() }
        case .listening: finish()
        case .starting, .finishing: break
        }
    }

    /// Loads the chosen model and lets go of the other. The first load compiles GPU code.
    func prepare() async throws -> CohereEngine {
        let folder = prefs.mode.folder
        if let engine, engine.folder == folder { return engine.value }
        engine = nil
        let url = Preferences.models.appending(path: folder)
        let e = try await Task.detached(priority: .userInitiated) { try CohereEngine(folder: url) }.value
        engine = (folder, e)
        return e
    }

    private func start() async {
        state = .starting
        notice = nil
        generation += 1
        let g = generation
        do {
            guard prefs.isInstalled(prefs.mode) else { throw Problem("The speech models are not installed. Run scripts/setup-models.sh.") }
            guard Typist.isTrusted else {
                if !askedForTrust { askedForTrust = true; Typist.requestTrust() }   // once: after that, the menu has a button
                throw Problem("Allow Interject under Accessibility, so it can type for you")
            }
            if capture is AudioCapture, await !AudioCapture.requestPermission() {
                throw Problem("Allow the microphone in System Settings › Privacy & Security")
            }
            let e = try await prepare()
            e.language = prefs.language; e.clean = prefs.removeFillers
            guard typist.start() else { throw Problem("macOS did not let Interject type. Turn it off and on under Accessibility.") }
            weaver = Weaver()
            weaver.wordCorrections = prefs.corrections
            weaver.style = prefs.textStyle
            weaver.isOrdinaryWord = { [weak self] w in MainActor.assumeIsolated { self?.isOrdinary(w) ?? false } }
            weaver.commands = prefs.voiceCommandsEnabled ? prefs.voiceCommands : []
            placeRead = 0
            let vad = try SileroDetector(url: Bundle.main.url(forResource: "silero-vad", withExtension: "mlmodelc")!)
            let s = LiveSession(live: e, final: e, vad: vad, options: speed()) { [weak self] e in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(e, g) } }
            }
            session = s
            capture.onSamples = { [weak self] samples in
                s.append(samples)
                let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
                let level = min(1, max(0, (20 * log10(max(rms, 1e-6)) + 55) / 40))   // about -55 to -15 dB
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.audioLevel = level
                        self?.indicator.level(level)
                    }
                }
            }
            try capture.start()
            let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pump() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            lastWarm = ProcessInfo.processInfo.systemUptime
            warmQueue.async { e.warmIfIdle() }
            play(startSound)
            state = .listening
        } catch {
            typist.stop()
            session = nil
            notice = error.localizedDescription
            NSSound.beep()
            state = .idle
        }
    }

    /// Nano can say when each word ended, so it checks every 0.1 s and types a word once it ended a moment ago.
    /// Without word times, checks that close together often agree on a half-heard word, so they stay 0.3 s apart.
    /// Measured on 3.5 minutes of LibriSpeech on an M1 Pro: words appear 0.36 s after they are said (0.42 s by
    /// agreement alone) with the same accuracy, or 0.26 s with Quicker Words at about one more wrong word in a hundred.
    private func speed() -> LiveSession.Options {
        var o = LiveSession.Options()
        guard prefs.mode == .fast, prefs.language != "zh", prefs.language != "ja" else { return o }
        o.interval = 0.1; o.tail = 0.3; o.settle = prefs.quickWords ? 0.15 : 0.25
        return o
    }

    private func receive(_ e: LiveSession.Event, _ g: Int) {
        guard g == generation else { return }
        if case let .failed(m) = e { notice = m }
        weaver.receive(e)
        pump()
    }

    /// Updates active voice commands live while listening.
    func refreshCommands() {
        weaver.commands = prefs.voiceCommandsEnabled ? prefs.voiceCommands : []
    }

    /// Updates active spelling replacements live while listening.
    func refreshCorrections() {
        weaver.wordCorrections = prefs.corrections
    }

    /// Updates punctuation, informal mode, and filler filtering live while listening.
    func refreshStyle() {
        weaver.style = prefs.textStyle
    }

    func dismissLearned(_ item: LearnedItem) {
        recentlyLearned.removeAll { $0.id == item.id }
    }

    func undoLearned(_ item: LearnedItem) {
        prefs.corrections.entries[Corrections.normalizeKey(item.heard)] = nil
        refreshCorrections()
        dismissLearned(item)
    }

#if DEBUG
    func seedPreview(last: String, learned: [LearnedItem]) {
        self.last = last
        self.recentlyLearned = learned
    }
#endif

    private func perform(_ outputs: [Weaver.Output]) {
        guard !outputs.isEmpty else { return }
        typist.perform(outputs)
        if outputs.contains(.action(.stopDictation)), state == .listening {
            finish()
        }
    }

    /// Types whatever is ready.
    private func pump() {
        guard session != nil else { return }
        typist.drain()
        let now = ProcessInfo.processInfo.systemUptime
        if state == .listening, !weaver.hasSpeech, now - lastWarm >= 2.0, let e = engine?.value {
            lastWarm = now
            warmQueue.async { e.warmIfIdle() }
        }
        guard !isMenuOpen else { return }
        if weaver.hasSpeech || weaver.isHolding {
            if !weaver.isHolding {
                guard now > settled else { showIndicator(); return }   // the app is still moving the caret
                look()
                guard place.canType else { showIndicator(); return }
            }
            perform(weaver.advance(to: now))
        } else if weaver.isTyping {
            _ = weaver.advance(to: now)   // clears `isTyping` once the pause after typing ends
        }
        showIndicator()
    }

    /// Finds out where the caret is, at most a few times a second.
    private func look() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - placeRead > 0.25 {
            place = typist.place(); placeRead = now
#if DEBUG
            if Demo.isOn { place.canType = place.canType && Demo.isInFront }
#endif
            if place.canType { weaver.setContext(place.before) }
        }
        if place.canType {
            if notice == Self.noBox || notice == Self.passwordBox { notice = nil }
        } else {
            notice = place.password ? Self.passwordBox : Self.noBox
        }
    }

    /// A key or click from the user. Returns true if it has to wait.
    private func key(_ k: Weaver.Key, _ t: TimeInterval) -> Bool {
        guard let session, state == .listening || state == .finishing, weaver.isHolding || !isMenuOpen else { return false }
        if !weaver.isHolding {
            if weaver.hasSpeech { look() }
            if !place.canType {   // not in a text box, so it is a command: let it through and look again
                weaver.loseContext(); placeRead = 0
                return false
            }
        }
        let r = weaver.press(k, at: t)
        if k == .other { placeRead = 0; settled = ProcessInfo.processInfo.systemUptime + 0.15 }
        if r.cut { session.cut(at: capture.sampleIndex(at: t)) }
        if !r.output.isEmpty { DispatchQueue.main.async { [self] in perform(r.output) } }   // once the key is queued
        showIndicator()
        return r.hold
    }

    func finish() {
        guard state == .listening, let session else { return }
        state = .finishing
        play(stopSound)
        capture.stop()
        let g = generation
        session.stop { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, g == self.generation { self.close() } } }
        }
    }

    private func close() {
        if isMenuOpen { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in close() }; return }
        timer?.invalidate(); timer = nil
        placeRead = 0; look()
        let unsaid = weaver.finish()
        if place.canType { perform(unsaid); notice = nil }
        else if !unsaid.isEmpty { notice = "The last words had no text box. Use Copy Last Dictation." }
        typist.stop()
        session = nil
        if !weaver.spoken.isEmpty { last = weaver.spoken }
        var c = prefs.corrections
        var learnedNow: [LearnedItem] = []
        for x in weaver.corrections {
            for (h, k) in c.learn(heard: x.heard, kept: x.kept, isOrdinaryWord: isOrdinary) {
                learnedNow.append(LearnedItem(heard: h.lowercased(), kept: k))
            }
        }
        if c != prefs.corrections { prefs.corrections = c }
        if !learnedNow.isEmpty { recentlyLearned = learnedNow }
        weaver = Weaver()
        audioLevel = 0
        state = .idle
    }

    private func isShortcut(_ e: CGEvent) -> Bool {
        guard e.type == .keyDown || e.type == .keyUp, let n = NSEvent(cgEvent: e) else { return false }
        return KeyCombo(event: n) == prefs.hotKey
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
