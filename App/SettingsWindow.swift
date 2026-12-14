import AppKit
import Carbon
import InterjectCore
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()

    private var window: NSWindow?
    private let recorder = ShortcutRecorder()

    func show() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SettingsView(recorder: recorder))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        recorder.stop()
    }

    func windowWillClose(_ notification: Notification) {
        recorder.stop()
    }
}

@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    private var monitor: Any?

    func start() {
        stop()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                self.stop()
            } else if let combo = KeyCombo(event: event) {
                Preferences.shared.hotKey = combo
                self.stop()
            }
            // Keep invalid keys out of other controls while waiting for a shortcut.
            return nil
        }
        if monitor == nil { isRecording = false }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }
}

@MainActor
private struct SettingsView: View {
    @ObservedObject private var preferences = Preferences.shared
    @ObservedObject var recorder: ShortcutRecorder
    @State private var misspelling = ""
    @State private var correction = ""
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var accessibilityTrusted = Paster.isTrusted

    private let languages = [
        "ar", "de", "el", "en", "es", "fr", "it",
        "ja", "ko", "nl", "pl", "pt", "vi", "zh"
    ]

    var body: some View {
        Form {
            Section("Shortcut") {
                HStack {
                    Text("Dictate")
                    Spacer()
                    Button(recorder.isRecording ? "Type a shortcut…" : preferences.hotKey.display) {
                        recorder.start()
                    }
                    .accessibilityLabel("Dictation shortcut")
                    .accessibilityValue(recorder.isRecording ? "Type a shortcut…" : preferences.hotKey.display)
                }
            }

            Section("Model") {
                Picker("Model", selection: $preferences.mode) {
                    ForEach(ModelMode.allCases, id: \.self) { mode in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.title)
                            Text(mode.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !preferences.isInstalled(mode) {
                                Text("Not downloaded")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(mode)
                        .disabled(!preferences.isInstalled(mode))
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }

            Section("Speech") {
                Picker("Language", selection: $preferences.language) {
                    ForEach(languages, id: \.self) { code in
                        Text(Locale.current.localizedString(forLanguageCode: code) ?? code)
                            .tag(code)
                    }
                }
                Toggle("Remove ums and false starts", isOn: $preferences.removeFillers)
            }

            Section("Learned words") {
                if preferences.corrections.entries.isEmpty {
                    Text("Fix a name in your dictation and it will be remembered here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(preferences.corrections.entries.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text("\(key) → \(preferences.corrections.entries[key] ?? "")")
                        Spacer()
                        Button {
                            preferences.corrections.entries.removeValue(forKey: key)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete correction for \(key)")
                    }
                }
                HStack {
                    TextField("Misspelling", text: $misspelling)
                        .accessibilityLabel("Misspelling")
                    Text("→").foregroundStyle(.secondary)
                    TextField("Correct word", text: $correction)
                        .accessibilityLabel("Correct word")
                    Button("Add", action: addCorrection)
                        .disabled(!canAddCorrection)
                }
            }

            Section("General") {
                Toggle("Open at login", isOn: Binding(
                    get: { loginStatus == .enabled },
                    set: { setOpenAtLogin($0) }
                ))
                if loginStatus == .requiresApproval {
                    Text("Allow this app in System Settings → General → Login Items & Extensions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let loginError {
                    Text(loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Text("Accessibility")
                    Spacer()
                    if accessibilityTrusted {
                        Text("Allowed").foregroundStyle(.secondary)
                    } else {
                        Button("Allow access…") {
                            Paster.requestTrust()
                            accessibilityTrusted = Paster.isTrusted
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 620)
        .onAppear(perform: refreshStatus)
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        }
    }

    private var trimmedMisspelling: String {
        misspelling.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var trimmedCorrection: String {
        correction.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canAddCorrection: Bool {
        [trimmedMisspelling, trimmedCorrection].allSatisfy {
            !$0.isEmpty && !$0.contains(where: { $0.isWhitespace })
        }
    }

    private func addCorrection() {
        guard canAddCorrection else { return }
        preferences.corrections.entries[trimmedMisspelling] = trimmedCorrection
        misspelling = ""
        correction = ""
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = error.localizedDescription
        }
        loginStatus = SMAppService.mainApp.status
    }

    private func refreshStatus() {
        loginStatus = SMAppService.mainApp.status
        accessibilityTrusted = Paster.isTrusted
    }
}
