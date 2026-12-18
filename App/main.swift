import AppKit
import Carbon
import Combine
import ServiceManagement
import SwiftUI

/// The menu bar icon, its native SwiftUI popover, and a quick right-click menu.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let dictation = Dictation(), prefs = Preferences.shared
    private lazy var wordsWindow = WordsWindowController(dictation: dictation, prefs: prefs)
    private let popoverState = PopoverState()
    private let popover = NSPopover()
    private var hotKey: HotKey?, watching: Set<AnyCancellable> = []
    private var outsideClickMonitor: Any?
    private var recordGeneration = 0

    func applicationDidFinishLaunching(_: Notification) {
        configurePopover()
        configureStatusItem()
        dictation.onChange = { [weak self] in self?.icon() }
        icon()
#if DEBUG
        handleDebugSnapshots()
#endif
        prefs.$hotKey.sink { [weak self] in self?.register($0) }.store(in: &watching)
        prefs.$mode.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, dictation.state == .idle, prefs.isInstalled(prefs.mode) else { return }
            Task { do { _ = try await self.dictation.prepare() } catch { NSLog("Could not load the model: %@", "\(error)") } }
        }.store(in: &watching)
    }

    private func configureStatusItem() {
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func configurePopover() {
        popoverState.onToggleDictation = { [weak self] in
            guard let self else { return }
            self.closePopover()
            NSApp.hide(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.dictation.toggle() }
        }
        popoverState.onStartRecording = { [weak self] in self?.startRecordingShortcut() }
        popoverState.onCancelRecording = { [weak self] in self?.finishRecordingShortcut(nil) }
        popoverState.onRequestTrust = { [weak self] in
            Typist.requestTrust()
            self?.closePopover()
        }
        popoverState.onOpenWords = { [weak self] in
            self?.closePopover()
            self?.wordsWindow.show()
        }
        popoverState.onToggleLogin = { [weak self] in self?.toggleLogin() }
        popoverState.onQuit = { NSApplication.shared.terminate(nil) }

        let root = MenuPopoverView(dictation: dictation, prefs: prefs, state: popoverState)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    private func register(_ combo: KeyCombo) {
        hotKey = nil
        hotKey = HotKey(combo) { [weak self] in MainActor.assumeIsolated { self?.dictation.toggle() } }
        popoverState.hotKeyConflict = hotKey == nil
    }

    private func icon() {
        guard let button = item.button else { return }
        let image: NSImage?
        let label: String
        if let notice = dictation.notice {
            label = notice
            image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: label)?
                .withSymbolConfiguration(.init(paletteColors: [.black, .systemOrange]))
            image?.isTemplate = false
        } else {
            switch dictation.state {
            case .idle:
                label = "Interject"
                image = NSImage(systemSymbolName: "waveform", accessibilityDescription: label)
                image?.isTemplate = true
            case .starting:
                label = "Interject, getting ready"
                image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: label)
                image?.isTemplate = true
            case .listening:
                label = "Interject, listening"
                image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: label)?
                    .withSymbolConfiguration(.init(paletteColors: [.white, .systemRed]))
                image?.isTemplate = false
            case .finishing:
                label = "Interject, finishing"
                image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: label)
                image?.isTemplate = true
            }
        }
        button.title = ""
        button.image = image
        button.toolTip = label
    }

    // MARK: - Popover & Right-Click Quick Menu

    @objc private func statusClicked() {
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
            || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if isRightClick {
            closePopover()
            showQuickMenu()
            return
        }
        if popover.isShown { closePopover() } else { openPopover() }
    }

    private func openPopover() {
        guard let button = item.button else { return }
        popoverState.refresh()
        dictation.isMenuOpen = true
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.closePopover() }
            }
        }
    }

    private func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverDidClose(_: Notification) {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if popoverState.isRecordingShortcut { finishRecordingShortcut(nil) }
        DispatchQueue.main.async { [self] in dictation.isMenuOpen = false }
    }

    private func showQuickMenu() {
        let m = NSMenu()
        m.autoenablesItems = false
        let on = dictation.state == .listening
        let toggle = NSMenuItem(
            title: on ? "Stop Dictation (\(prefs.hotKey.display))" : "Start Dictation (\(prefs.hotKey.display))",
            action: #selector(quickToggle), keyEquivalent: ""
        )
        toggle.target = self
        toggle.isEnabled = dictation.state == .idle || dictation.state == .listening
        m.addItem(toggle)

        let copy = NSMenuItem(title: "Copy Last Dictation", action: dictation.last.isEmpty ? nil : #selector(copyLast), keyEquivalent: "")
        copy.target = self
        copy.isEnabled = !dictation.last.isEmpty
        m.addItem(copy)

        m.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Interject", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(quit)

        guard let button = item.button else { return }
        dictation.isMenuOpen = true
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
        DispatchQueue.main.async { [self] in dictation.isMenuOpen = false }
    }

    @objc private func quickToggle() { dictation.toggle() }
    @objc private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(dictation.last, forType: .string)
    }

    private func toggleLogin() {
        let app = SMAppService.mainApp
        do { if app.status == .enabled { try app.unregister() } else { try app.register() } }
        catch { NSLog("Open at login: %@", "\(error)") }
        if app.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        popoverState.refresh()
    }

    // MARK: - Inline Shortcut Recording

    private func startRecordingShortcut() {
        guard dictation.state == .idle, dictation.typist.start() else { return }
        recordGeneration += 1
        let g = recordGeneration
        popoverState.isRecordingShortcut = true
        hotKey = nil   // so the current shortcut can be pressed again
        dictation.typist.capture = { [weak self] e in
            if e.keyCode == UInt16(kVK_Escape) { self?.finishRecordingShortcut(nil) }
            else if let c = KeyCombo(event: e) { self?.finishRecordingShortcut(c) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, recordGeneration == g, popoverState.isRecordingShortcut else { return }
            finishRecordingShortcut(nil)
        }
    }

    private func finishRecordingShortcut(_ combo: KeyCombo?) {
        guard popoverState.isRecordingShortcut else { return }
        popoverState.isRecordingShortcut = false
        dictation.typist.capture = nil
        DispatchQueue.main.async { [self] in
            dictation.typist.stop()
            if let combo { prefs.hotKey = combo } else { register(prefs.hotKey) }
            icon()
        }
    }

#if DEBUG
    private func handleDebugSnapshots() {
        guard CommandLine.arguments.count > 2 else { return }
        let out = URL(fileURLWithPath: CommandLine.arguments[2])
        if CommandLine.arguments[1] == "--indicator" {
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
                    dictation.indicator.snapshot(mode, levels: [0.2, 0.5, 0.85, 1.0, 0.8, 0.45, 0.2], dark: dark,
                                                 to: out.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
                }
            }
            exit(0)
        }
        if CommandLine.arguments[1] == "--popover" {
            for dark in [false, true] {
                let bg = dark ? Color(white: 0.14) : Color(white: 0.96)
                let wrapped = MenuPopoverView(dictation: dictation, prefs: prefs, state: popoverState)
                    .background(bg)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: wrapped)
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 316, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                win.contentView = host
                let size = host.fittingSize
                win.setContentSize(size)
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date() + 0.15)
                if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: r)
                    try? r.representation(using: .png, properties: [:])?.write(to: out.appending(path: "popover-\(dark ? "dark" : "light").png"))
                }
            }
            exit(0)
        }
        if CommandLine.arguments[1] == "--words" {
            let saved = prefs.corrections
            let demoDictation = Dictation()
            demoDictation.seedPreview(
                last: "Hi my name is Virut and I work on anti gravity with Aneke.",
                learned: [Dictation.LearnedItem(heard: "aneke", kept: "Anneke")]
            )
            prefs.corrections.set("virut", to: "Virat")
            prefs.corrections.set("for it", to: "Virat")
            prefs.corrections.set("anti gravity", to: "Antigravity")
            prefs.corrections.set("aneke", to: "Anneke")
            for dark in [false, true] {
                let bg = dark ? Color(white: 0.14) : Color(white: 0.96)
                let wrapped = WordsManagerView(dictation: demoDictation, prefs: prefs)
                    .frame(width: 490, height: 540)
                    .background(bg)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: wrapped)
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 540), styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                win.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: 490, height: 540)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date() + 0.15)
                if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: r)
                    try? r.representation(using: .png, properties: [:])?.write(to: out.appending(path: "words-\(dark ? "dark" : "light").png"))
                }
            }
            prefs.corrections = saved
            exit(0)
        }
    }
#endif
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
