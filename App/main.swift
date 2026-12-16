import AppKit
import Carbon
import Combine
import ServiceManagement

/// The menu bar icon and its menu, which holds every setting.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let dictation = Dictation(), prefs = Preferences.shared
    private var hotKey: HotKey?, watching: Set<AnyCancellable> = [], isRecording = false

    func applicationDidFinishLaunching(_: Notification) {
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; item.menu = menu
        dictation.onChange = { [weak self] in self?.icon() }
        icon()
#if DEBUG
        if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--indicator" {   // --indicator outdir: pictures of the pill
            let out = URL(fileURLWithPath: CommandLine.arguments[2])
            let modes: [(String, Indicator.Mode)] = [
                ("starting", .starting),
                ("listening", .listening(preview: "", typing: false)),
                ("preview", .listening(preview: "My name is", typing: false)),
                ("typing", .listening(preview: "", typing: true)),
                ("finishing", .finishing),
                ("warning", .warning("Click in a text box to continue")),
            ]
            for (name, mode) in modes {
                for dark in [false, true] {
                    dictation.indicator.snapshot(mode, levels: [0.2, 0.7, 1, 0.5, 0.3], dark: dark, to: out.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
                }
            }
            exit(0)
        }
#endif
        prefs.$hotKey.sink { [weak self] in self?.register($0) }.store(in: &watching)
        prefs.$mode.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, dictation.state == .idle, prefs.isInstalled(prefs.mode) else { return }
            Task { do { _ = try await self.dictation.prepare() } catch { NSLog("Could not load the model: %@", "\(error)") } }
        }.store(in: &watching)
    }

    private func register(_ combo: KeyCombo) {
        hotKey = nil
        hotKey = HotKey(combo) { [weak self] in MainActor.assumeIsolated { self?.dictation.toggle() } }
    }

    private func icon() {
        guard !isRecording else { return }
        let (name, label) = switch dictation.state {
        case _ where dictation.notice != nil: ("exclamationmark.triangle", dictation.notice!)
        case .idle: ("waveform", "Interject")
        case .starting: ("ellipsis", "Interject, getting ready")
        case .listening: ("waveform.circle.fill", "Interject, listening")
        case .finishing: ("waveform.circle", "Interject, finishing")
        }
        item.button?.title = ""
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        item.button?.toolTip = label
    }

    // MARK: Menu

    func menuWillOpen(_: NSMenu) { dictation.isMenuOpen = true }
    func menuDidClose(_: NSMenu) { DispatchQueue.main.async { [self] in dictation.isMenuOpen = false } }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        if let n = dictation.notice { m.addItem(entry(n)); m.addItem(.separator()) }
        let on = dictation.state == .listening
        m.addItem(entry(on ? "Stop Dictation (\(prefs.hotKey.display))" : "Start Dictation (\(prefs.hotKey.display))", #selector(toggle)))
        if hotKey == nil { m.addItem(entry("\(prefs.hotKey.display) is used by another app")) }
        if !Typist.isTrusted { m.addItem(entry("Allow Interject to Type…", #selector(trust), detail: "Opens Accessibility in System Settings")) }
        m.addItem(entry("Copy Last Dictation", dictation.last.isEmpty ? nil : #selector(copyLast)))

        m.addItem(.sectionHeader(title: "Model"))
        for mode in ModelMode.allCases {
            let there = prefs.isInstalled(mode)
            m.addItem(entry(mode.title, there && dictation.state == .idle ? #selector(pickModel) : nil, mode.rawValue, on: prefs.mode == mode,
                            detail: there ? mode.detail : "Not downloaded"))
        }

        m.addItem(.sectionHeader(title: "Settings"))
        let idle = dictation.state == .idle
        let names = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"].map { ($0, Self.name($0)) }.sorted { $0.1 < $1.1 }
        m.addItem(sub("Language: \(Self.name(prefs.language))", names.map { entry($0.1, idle ? #selector(pickLanguage) : nil, $0.0, on: prefs.language == $0.0) }))
        m.addItem(entry("Change Shortcut…", Typist.isTrusted && idle ? #selector(record) : nil))
        m.addItem(entry("Remove Ums and False Starts", idle ? #selector(toggleFillers) : nil, on: prefs.removeFillers))
        m.addItem(entry("Quicker Words", idle && prefs.mode == .fast ? #selector(toggleQuick) : nil, on: prefs.quickWords,
                        detail: "About a quarter of a second sooner, a few more mistakes"))
        m.addItem(entry("Show Listening Window", #selector(toggleIndicator), on: prefs.showIndicator))
        m.addItem(entry("Play Start and Stop Sounds", #selector(toggleSounds), on: prefs.playSounds))
        let words = prefs.corrections.entries.sorted { $0.key < $1.key }
        m.addItem(sub("Learned Words", words.isEmpty
            ? [entry("None yet", detail: "Backspace over a misheard name and retype it")]
            : [entry("Choose a word to forget it")] + words.map { entry("\($0.key) → \($0.value)", #selector(forget), $0.key) }))
        m.addItem(entry("Open at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled))
        m.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Interject", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(quit)
    }

    private static func name(_ code: String) -> String { Locale.current.localizedString(forLanguageCode: code) ?? code }
    private func entry(_ title: String, _ action: Selector? = nil, _ value: String? = nil, on: Bool = false, detail: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self; i.isEnabled = action != nil; i.representedObject = value; i.state = on ? .on : .off; i.subtitle = detail
        return i
    }
    private func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), m = NSMenu()
        m.autoenablesItems = false; m.items = items; i.submenu = m
        return i
    }

    @objc private func toggle() { dictation.toggle() }
    @objc private func trust() { Typist.requestTrust() }
    @objc private func copyLast() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(dictation.last, forType: .string) }
    @objc private func pickModel(_ i: NSMenuItem) { if let m = (i.representedObject as? String).flatMap(ModelMode.init) { prefs.mode = m } }
    @objc private func pickLanguage(_ i: NSMenuItem) { if let l = i.representedObject as? String { prefs.language = l } }
    @objc private func toggleFillers() { prefs.removeFillers.toggle() }
    @objc private func toggleQuick() { prefs.quickWords.toggle() }
    @objc private func toggleIndicator() { prefs.showIndicator.toggle(); dictation.showIndicator() }
    @objc private func toggleSounds() { prefs.playSounds.toggle() }
    @objc private func forget(_ i: NSMenuItem) { if let w = i.representedObject as? String { prefs.corrections.entries[w] = nil } }
    @objc private func toggleLogin() {
        let app = SMAppService.mainApp
        do { if app.status == .enabled { try app.unregister() } else { try app.register() } } catch { NSLog("Open at login: %@", "\(error)") }
        if app.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    /// Takes the next key press as the shortcut. The menu bar shows that it is waiting.
    @objc private func record() {
        guard dictation.typist.start() else { return }
        isRecording = true
        hotKey = nil   // so the current shortcut can be pressed again
        item.button?.image = nil
        item.button?.title = "Press a shortcut, or esc"
        func done(_ combo: KeyCombo?) {
            guard isRecording else { return }
            isRecording = false
            dictation.typist.capture = nil
            DispatchQueue.main.async { [self] in
                dictation.typist.stop()
                if let combo { prefs.hotKey = combo } else { register(prefs.hotKey) }
                icon()
            }
        }
        dictation.typist.capture = { e in
            if e.keyCode == UInt16(kVK_Escape) { done(nil) } else if let c = KeyCombo(event: e) { done(c) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { done(nil) }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
