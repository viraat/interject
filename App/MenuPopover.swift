import AppKit
import Combine
import InterjectCore
import ServiceManagement
import SwiftUI

/// Bridges AppDelegate actions and reactive menu-bar state into the SwiftUI popover.
@MainActor final class PopoverState: ObservableObject {
    @Published var isRecordingShortcut = false
    @Published var hotKeyConflict = false
    @Published var isTrusted = Typist.isTrusted
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled

    var onToggleDictation: () -> Void = {}
    var onStartRecording: () -> Void = {}
    var onCancelRecording: () -> Void = {}
    var onRequestTrust: () -> Void = {}
    var onOpenWords: () -> Void = {}
    var onToggleLogin: () -> Void = {}
    var onQuit: () -> Void = {}

    func refresh() {
        isTrusted = Typist.isTrusted
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Native macOS menu bar popover holding dictation controls, last-dictation preview, and all settings.
struct MenuPopoverView: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var prefs: Preferences
    @ObservedObject var state: PopoverState

    @State private var copied = false
    @State private var showCommands = false
    @State private var showWords = false
    @State private var newPhrase = ""
    @State private var newAction: VoiceAction = .enter
    @State private var newHeard = ""
    @State private var newKept = ""

    private static let languages: [(code: String, name: String)] =
        ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]
        .map { ($0, Locale.current.localizedString(forLanguageCode: $0) ?? $0) }
        .sorted { $0.name < $1.name }

    private var isIdle: Bool { dictation.state == .idle }
    private var isListening: Bool { dictation.state == .listening }
    private var isBusy: Bool { dictation.state == .starting || dictation.state == .finishing }
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.0" }

    var body: some View {
        VStack(spacing: 12) {
            header
            primaryAction
            if let banner = activeBanner {
                warningBanner(banner.message, showAccessibility: banner.needsTrust)
            }
            if !dictation.last.isEmpty {
                lastDictationCard
            }
            if !dictation.recentlyLearned.isEmpty {
                recentlyLearnedPill
            }
            modelPicker
            settingsCard
            voiceCommandsCard
            learnedWordsCard
            footer
        }
        .padding(14)
        .frame(width: 316)
        .animation(.easeInOut(duration: 0.16), value: showCommands)
        .animation(.easeInOut(duration: 0.16), value: showWords)
        .animation(.easeInOut(duration: 0.16), value: state.isRecordingShortcut)
        .animation(.easeInOut(duration: 0.16), value: dictation.state)
    }

    // MARK: - Header & Hero Action

    private var header: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isListening ? Color.red.opacity(0.16) : Color.accentColor.opacity(0.14))
                    .frame(width: 26, height: 26)
                Image(systemName: isListening ? "waveform.circle.fill" : "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isListening ? Color.red : Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Interject")
                    .font(.system(size: 13, weight: .semibold))
                Text("Speak and type together")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            statusBadge
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isListening ? .red : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(isListening ? Color.red.opacity(0.12) : Color.primary.opacity(0.06))
        )
    }

    private var statusColor: Color {
        switch dictation.state {
        case .idle: (!state.isTrusted || dictation.notice != nil) ? .orange : .green
        case .starting, .finishing: .orange
        case .listening: .red
        }
    }

    private var statusText: String {
        switch dictation.state {
        case .idle:
            if !state.isTrusted { "Setup" }
            else if dictation.notice != nil { "Notice" }
            else { "Ready" }
        case .starting: "Starting"
        case .listening: "Listening"
        case .finishing: "Finishing"
        }
    }

    private var primaryAction: some View {
        Button(action: state.onToggleDictation) {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(actionTitle)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if isListening {
                    MiniLevelBars(level: dictation.audioLevel)
                }
                KeycapBadge(text: prefs.hotKey.display, onAccent: true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isListening ? Color.red : Color.accentColor)
                    .opacity(isBusy ? 0.65 : 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private var actionTitle: String {
        switch dictation.state {
        case .idle: "Start Dictation"
        case .starting: "Warming Up Model…"
        case .listening: "Stop Dictation"
        case .finishing: "Finishing…"
        }
    }

    // MARK: - Warnings

    private var activeBanner: (message: String, needsTrust: Bool)? {
        if !state.isTrusted {
            return ("Allow Interject under Accessibility so it can type for you.", true)
        }
        if let notice = dictation.notice {
            return (notice, false)
        }
        if state.hotKeyConflict {
            return ("\(prefs.hotKey.display) is used by another app. Pick a new shortcut below.", false)
        }
        return nil
    }

    private func warningBanner(_ message: String, showAccessibility: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showAccessibility {
                Button(action: state.onRequestTrust) {
                    Text("Open Accessibility Settings…")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.orange.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        )
    }

    // MARK: - Last Dictation

    private var lastDictationCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Last Dictation", systemImage: "text.quote")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: state.onOpenWords) {
                    HStack(spacing: 3) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Fix word")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(dictation.last, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(copied ? .green : .accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill((copied ? Color.green : Color.accentColor).opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            Text(dictation.last)
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.9))
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(cardBackground)
    }

    private var recentlyLearnedPill: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(dictation.recentlyLearned) { item in
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("Learned \(item.heard) → \(item.kept)")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button("Undo") { dictation.undoLearned(item) }
                        .font(.system(size: 10.5, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.orange)
                    Button { dictation.dismissLearned(item) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.green.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.green.opacity(0.25), lineWidth: 0.75))
    }

    // MARK: - Model Picker

    private var modelPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("MODEL")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            HStack(spacing: 6) {
                ForEach(ModelMode.allCases, id: \.self) { mode in
                    let installed = prefs.isInstalled(mode)
                    let selected = prefs.mode == mode
                    Button {
                        if installed && isIdle { prefs.mode = mode }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Image(systemName: mode == .fast ? "bolt.fill" : "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                Text(mode.title)
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            Text(installed ? (mode == .fast ? "Quickest · light GPU" : "Slight edge · 3× GPU") : "Not downloaded")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: selected ? 1 : 0.75)
                        )
                        .opacity(installed ? (isIdle ? 1 : 0.65) : 0.45)
                    }
                    .buttonStyle(.plain)
                    .disabled(!installed || !isIdle)
                }
            }
        }
    }

    // MARK: - Settings Card

    private var settingsCard: some View {
        VStack(spacing: 0) {
            settingRow(icon: "command", title: "Shortcut") {
                if state.isRecordingShortcut {
                    HStack(spacing: 6) {
                        Text("Press keys…")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.14)))
                        Button("Cancel", action: state.onCancelRecording)
                            .font(.system(size: 11))
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 6) {
                        KeycapBadge(text: prefs.hotKey.display, onAccent: false)
                        Button("Change", action: state.onStartRecording)
                            .font(.system(size: 11, weight: .medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(state.isTrusted && isIdle ? Color.accentColor : .secondary)
                            .disabled(!state.isTrusted || !isIdle)
                    }
                }
            }
            hairline
            settingRow(icon: "globe", title: "Language") {
                Picker("", selection: $prefs.language) {
                    ForEach(Self.languages, id: \.code) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .disabled(!isIdle)
            }
            hairline
            toggleRow(
                icon: "timer",
                title: "Quicker words",
                subtitle: "Faster settling (~0.26 s)",
                isOn: $prefs.quickWords,
                disabled: !isIdle || prefs.mode != .fast
            )
            hairline
            toggleRow(
                icon: "bubble.left",
                title: "Informal mode",
                subtitle: "Less caps & punctuation; keeps ? & .",
                isOn: Binding(
                    get: { prefs.informalMode },
                    set: { prefs.informalMode = $0; dictation.refreshStyle() }
                ),
                disabled: false
            )
            hairline
            settingRow(icon: "quote.opening", title: "Punctuation") {
                HStack(spacing: 5) {
                    styleChip(title: "Periods .", isOn: prefs.autoPeriods, disabled: false) {
                        prefs.autoPeriods.toggle()
                        dictation.refreshStyle()
                    }
                    styleChip(title: "Ellipses …", isOn: prefs.allowEllipses && !prefs.informalMode, disabled: prefs.informalMode) {
                        prefs.allowEllipses.toggle()
                        dictation.refreshStyle()
                    }
                }
            }
            hairline
            toggleRow(
                icon: "wand.and.stars",
                title: "Remove ums & ahs",
                isOn: Binding(
                    get: { prefs.removeFillers },
                    set: { prefs.removeFillers = $0; dictation.refreshStyle() }
                ),
                disabled: false
            )
            hairline
            toggleRow(
                icon: "capsule",
                title: "Floating indicator",
                isOn: Binding(
                    get: { prefs.showIndicator },
                    set: { prefs.showIndicator = $0; dictation.showIndicator() }
                ),
                disabled: false
            )
            hairline
            toggleRow(
                icon: "speaker.wave.2",
                title: "Start & stop sounds",
                isOn: $prefs.playSounds,
                disabled: false
            )
            hairline
            toggleRow(
                icon: "arrow.up.right.square",
                title: "Open at login",
                isOn: Binding(
                    get: { state.openAtLogin },
                    set: { _ in state.onToggleLogin() }
                ),
                disabled: false
            )
        }
        .background(cardBackground)
    }

    private func settingRow<Content: View>(icon: String, title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Content) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func toggleRow(icon: String, title: String, subtitle: String? = nil, isOn: Binding<Bool>, disabled: Bool) -> some View {
        settingRow(icon: icon, title: title, subtitle: subtitle) {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(disabled)
        }
        .opacity(disabled ? 0.55 : 1)
    }

    private func styleChip(title: String, isOn: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(isOn ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.1), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    // MARK: - Voice Commands

    private var voiceCommandsCard: some View {
        let activeCount = prefs.voiceCommands.filter(\.enabled).count
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    showCommands.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.circle")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                        Text("Voice Commands")
                            .font(.system(size: 12))
                        if prefs.voiceCommandsEnabled, activeCount > 0 {
                            Text("\(activeCount)")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(
                    get: { prefs.voiceCommandsEnabled },
                    set: { prefs.voiceCommandsEnabled = $0; dictation.refreshCommands() }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

                Button {
                    showCommands.toggle()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showCommands ? 90 : 0))
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if showCommands {
                hairline
                VStack(spacing: 8) {
                    HStack(spacing: 5) {
                        TextField("Phrase (e.g. okay send)", text: $newPhrase)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(size: 11.5))
                            .onSubmit(addCommand)
                        Picker("", selection: $newAction) {
                            ForEach(VoiceAction.allCases, id: \.self) { act in
                                Text(act.title).tag(act)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(width: 98)
                        Button(action: addCommand) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(canAddCommand ? Color.accentColor : Color.secondary.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAddCommand)
                    }

                    if prefs.voiceCommands.isEmpty {
                        HStack {
                            Text("No voice commands yet.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Restore Defaults") {
                                prefs.voiceCommands = VoiceCommand.defaults
                                dictation.refreshCommands()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(prefs.voiceCommands) { cmd in
                                    HStack(spacing: 6) {
                                        Button {
                                            toggleCommand(cmd.id)
                                        } label: {
                                            Image(systemName: cmd.enabled ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 12))
                                                .foregroundStyle(cmd.enabled && prefs.voiceCommandsEnabled ? Color.accentColor : .secondary)
                                        }
                                        .buttonStyle(.plain)
                                        Text("“\(cmd.phrase)”")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(cmd.enabled && prefs.voiceCommandsEnabled ? .primary : .secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 4)
                                        KeycapBadge(text: cmd.action.badge, onAccent: false)
                                            .help(cmd.action.title)
                                        Button {
                                            removeCommand(cmd.id)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 12))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove “\(cmd.phrase)”")
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.04)))
                                }
                            }
                        }
                        .frame(maxHeight: 130)
                    }
                }
                .padding(10)
            }
        }
        .background(cardBackground)
    }

    private var canAddCommand: Bool { !VoiceCommand.tokenize(newPhrase).isEmpty }

    private func addCommand() {
        let trimmed = newPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = VoiceCommand.tokenize(trimmed)
        guard !tokens.isEmpty else { return }
        // Replace any existing rule with the same normalized phrase so duplicates don't pile up.
        var list = prefs.voiceCommands
        if let idx = list.firstIndex(where: { $0.tokens == tokens }) {
            list[idx].phrase = trimmed
            list[idx].action = newAction
            list[idx].enabled = true
        } else {
            list.append(VoiceCommand(phrase: trimmed, action: newAction))
        }
        prefs.voiceCommands = list
        dictation.refreshCommands()
        newPhrase = ""
    }

    private func toggleCommand(_ id: UUID) {
        guard let idx = prefs.voiceCommands.firstIndex(where: { $0.id == id }) else { return }
        prefs.voiceCommands[idx].enabled.toggle()
        dictation.refreshCommands()
    }

    private func removeCommand(_ id: UUID) {
        prefs.voiceCommands.removeAll { $0.id == id }
        dictation.refreshCommands()
    }

    // MARK: - Learned Words

    private var learnedWordsCard: some View {
        let words = prefs.corrections.entries.sorted { $0.key < $1.key }
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    showWords.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "text.badge.checkmark")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                        Text("Learned Words")
                            .font(.system(size: 12))
                        if !words.isEmpty {
                            Text("\(words.count)")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button("Manage…", action: state.onOpenWords)
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)

                Button {
                    showWords.toggle()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showWords ? 90 : 0))
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if showWords {
                hairline
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        TextField("Misheard", text: $newHeard)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(size: 11.5))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        TextField("Actual", text: $newKept)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(size: 11.5))
                            .onSubmit(addWord)
                        Button(action: addWord) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(canAddWord ? Color.accentColor : Color.secondary.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAddWord)
                    }

                    if words.isEmpty {
                        Text("Backspace over a misheard name and retype it while dictating, or add one here.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(words, id: \.key) { entry in
                                    HStack(spacing: 6) {
                                        Text(entry.key)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.tertiary)
                                        Text(entry.value)
                                            .font(.system(size: 11.5, weight: .medium))
                                        Spacer()
                                        Button {
                                            prefs.corrections.entries[entry.key] = nil
                                            dictation.refreshCorrections()
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 12))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Forget \(entry.key)")
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.04)))
                                }
                            }
                        }
                        .frame(maxHeight: 110)
                    }
                }
                .padding(10)
            }
        }
        .background(cardBackground)
    }

    private var canAddWord: Bool {
        !Corrections.normalizeKey(newHeard).isEmpty &&
        !newKept.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func addWord() {
        let heard = Corrections.normalizeKey(newHeard)
        let kept = newKept.trimmingCharacters(in: .whitespaces)
        guard !heard.isEmpty, !kept.isEmpty else { return }
        prefs.corrections.set(heard, to: kept)
        dictation.refreshCorrections()
        newHeard = ""
        newKept = ""
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            HStack(spacing: 4) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 10))
                Text("On-device · v\(version)")
                    .font(.system(size: 10.5))
            }
            .foregroundStyle(.tertiary)
            Spacer()
            Button("Quit", action: state.onQuit)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Shared Styling

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 0.75)
            .padding(.horizontal, 10)
    }
}

private struct KeycapBadge: View {
    let text: String
    let onAccent: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(onAccent ? Color.white.opacity(0.2) : Color.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(onAccent ? Color.white.opacity(0.25) : Color.primary.opacity(0.12), lineWidth: 0.75)
            )
    }
}

private struct MiniLevelBars: View {
    let level: Float
    private let weights: [CGFloat] = [0.45, 0.85, 1.0, 0.75, 0.4]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(0.9))
                    .frame(width: 2.5, height: 4 + CGFloat(level) * 12 * weights[i])
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
