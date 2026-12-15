import AppKit
import InterjectCore

/// One dictation at a time: listens, and types into the app in front as words settle.
@MainActor final class Dictation {
    enum State { case idle, starting, listening, finishing }
    private(set) var state = State.idle { didSet { onChange?() } }
    /// Something the user should know, shown in the menu and as a warning icon.
    private(set) var notice: String? { didSet { if notice != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    private(set) var last = ""
    /// While our own menu is open, typed words would go to it.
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

    init() {
#if DEBUG
        if Demo.isOn { capture = Demo.source; DispatchQueue.main.async { [self] in Demo.run(self) } }
#endif
        capture.onError = { [weak self] m in self?.notice = m }
        typist.passes = { [weak self] e in self?.isShortcut(e) ?? false }
        typist.onKey = { [weak self] k, t in self?.key(k, t) ?? false }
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
                Typist.requestTrust()
                throw Problem("Allow Interject under Accessibility, so it can type for you")
            }
            if capture is AudioCapture, await !AudioCapture.requestPermission() {
                throw Problem("Allow the microphone in System Settings › Privacy & Security")
            }
            let e = try await prepare()
            e.language = prefs.language; e.clean = prefs.removeFillers
            guard typist.start() else { throw Problem("macOS did not let Interject type. Turn it off and on under Accessibility.") }
            let words = prefs.corrections
            weaver = Weaver()
            weaver.correct = { words.apply(to: $0) }
            weaver.isOrdinaryWord = { [weak self] w in MainActor.assumeIsolated { self?.isOrdinary(w) ?? false } }
            placeRead = 0
            let vad = try SileroDetector(url: Bundle.main.url(forResource: "silero-vad", withExtension: "mlmodelc")!)
            let s = LiveSession(live: e, final: e, vad: vad) { [weak self] e in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(e, g) } }
            }
            session = s
            capture.onSamples = { s.append($0) }
            try capture.start()
            let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pump() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            state = .listening
        } catch {
            typist.stop()
            session = nil
            notice = error.localizedDescription
            NSSound.beep()
            state = .idle
        }
    }

    private func receive(_ e: LiveSession.Event, _ g: Int) {
        guard g == generation else { return }
        if case let .failed(m) = e { notice = m }
        weaver.receive(e)
        pump()
    }

    /// Types whatever is ready.
    private func pump() {
        guard session != nil else { return }
        typist.drain()
        guard weaver.hasSpeech || weaver.isHolding, !isMenuOpen else { return }
        if !weaver.isHolding {
            guard ProcessInfo.processInfo.systemUptime > settled else { return }   // the app is still moving the caret
            look()
            guard place.canType else { return }
        }
        typist.perform(weaver.advance(to: ProcessInfo.processInfo.systemUptime))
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
        if place.canType { if notice == Self.noBox { notice = nil } } else { notice = Self.noBox }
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
        if !r.output.isEmpty { DispatchQueue.main.async { [self] in typist.perform(r.output) } }   // once the key is queued
        return r.hold
    }

    func finish() {
        guard state == .listening, let session else { return }
        state = .finishing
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
        if place.canType { typist.perform(unsaid); notice = nil }
        else if !unsaid.isEmpty { notice = "The last words had no text box. Use Copy Last Dictation." }
        typist.stop()
        session = nil
        if !weaver.spoken.isEmpty { last = weaver.spoken }
        var c = prefs.corrections
        for x in weaver.corrections { _ = c.learn(heard: x.heard, kept: x.kept, isOrdinaryWord: isOrdinary) }
        if c != prefs.corrections { prefs.corrections = c }
        weaver = Weaver()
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
