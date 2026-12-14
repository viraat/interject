import AppKit
import Combine

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let dictation = Dictation(), prefs = Preferences.shared
    private var hotKey: HotKey?, watching: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.mainMenu = Self.editMenu()   // without one, ⌘C and friends do nothing in the box
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        dictation.onState = { [weak self] in self?.icon($0) }
        icon(.idle)
#if DEBUG
        if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "--settings" {   // --settings x outdir
            SettingsWindow.shared.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Demo.snap(NSApp.windows.first { $0.title == "Settings" }!, "settings"); exit(0) }
        }
#endif
        prefs.$hotKey.sink { [weak self] combo in
            guard let self else { return }
            hotKey = nil
            hotKey = HotKey(combo) { [weak self] in MainActor.assumeIsolated { self?.dictation.toggle() } }
            if hotKey == nil { NSLog("Shortcut %@ is taken by another app", combo.display) }
        }.store(in: &watching)
        prefs.$mode.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, dictation.state == .idle, prefs.isInstalled(prefs.mode) else { return }
            Task { do { try await self.dictation.prepare() } catch { NSLog("Could not load the models: %@", "\(error)") } }
        }.store(in: &watching)
    }

    private func icon(_ s: Dictation.State) {
        let on = s == .listening
        item.button?.image = NSImage(systemSymbolName: on ? "waveform.circle.fill" : "waveform", accessibilityDescription: on ? "Interject, listening" : "Interject")
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ a: Selector?, _ k: String = "") { let i = m.addItem(withTitle: t, action: a, keyEquivalent: k); i.target = self }
        add(dictation.state == .listening ? "Stop and insert (\(prefs.hotKey.display))" : "Start dictation (\(prefs.hotKey.display))", #selector(toggle))
        if hotKey == nil { add("Shortcut \(prefs.hotKey.display) is in use by another app", nil) }
        if !dictation.last.isEmpty { add("Copy last dictation", #selector(copyLast)) }
        m.addItem(.separator())
        for mode in ModelMode.allCases {
            let i = m.addItem(withTitle: mode.title, action: prefs.isInstalled(mode) && dictation.state == .idle ? #selector(pick(_:)) : nil, keyEquivalent: "")
            i.target = self; i.representedObject = mode.rawValue; i.state = prefs.mode == mode ? .on : .off; i.toolTip = mode.detail
        }
        m.addItem(.separator())
        add("Settings…", #selector(settings), ",")
        m.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func toggle() { dictation.toggle() }
    @objc private func copyLast() { Paster.copy(dictation.last) }
    @objc private func pick(_ i: NSMenuItem) { if let r = i.representedObject as? String, let m = ModelMode(rawValue: r) { prefs.mode = m } }
    @objc private func settings() { SettingsWindow.shared.show() }

    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select all", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(NSMenuItem())   // the app menu slot
        let i = NSMenuItem(); i.submenu = edit; main.addItem(i)
        return main
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
