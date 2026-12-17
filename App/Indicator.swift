import AppKit
import SwiftUI

/// A small floating pill that shows Interject is listening and previews live unsettled words.
/// It never takes focus, so keys keep going to the text box. Drag it anywhere; it remembers where.
@MainActor final class Indicator {
    enum Mode: Equatable {
        case starting
        case listening(preview: String, typing: Bool)
        case finishing
        case warning(String)
    }

    /// Called when the user clicks the hover stop button on the pill.
    var onStop: (() -> Void)? {
        didSet { model.onStop = onStop }
    }

    fileprivate final class Model: ObservableObject {
        @Published var mode = Mode.listening(preview: "", typing: false)
        @Published var levels = [Float](repeating: 0, count: 7)
        var onStop: (() -> Void)?
        var onLayoutChange: (() -> Void)?
    }
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let model = Model()
    private let panel: Panel
    private let host: NSHostingView<Pill>
    private var trail = [Float](repeating: 0, count: 4)

    init() {
        host = NSHostingView(rootView: Pill(model: model))
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 38), styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = host
        model.onLayoutChange = { [weak self] in DispatchQueue.main.async { self?.fit() } }
        if !panel.setFrameUsingName("Indicator") { place() }
        panel.setFrameAutosaveName("Indicator")
    }

    func show(_ mode: Mode) {
        if model.mode != mode { model.mode = mode; DispatchQueue.main.async { [self] in fit() } }   // once the view has updated
        fit()
        if !panel.isVisible {
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { place() }
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel.orderOut(nil)
        trail = [Float](repeating: 0, count: 4)
        model.levels = [Float](repeating: 0, count: 7)
    }

    /// Microphone loudness, 0 to 1, about ten times a second. Builds a symmetrical 7-bar voice waveform.
    func level(_ v: Float) {
        guard panel.isVisible, case .listening = model.mode else { return }
        trail = [v] + trail.prefix(3)
        // Center bar is live; outer bars echo slightly earlier frames with natural taper.
        model.levels = [
            trail[3] * 0.45,
            trail[2] * 0.72,
            trail[1] * 0.92,
            trail[0],
            trail[1] * 0.88,
            trail[2] * 0.68,
            trail[3] * 0.42,
        ]
    }

    /// Keeps the centre where it was when the text changes length.
    private func fit() {
        let size = host.fittingSize, f = panel.frame
        guard size.width > 0, abs(size.width - f.width) > 0.5 || abs(size.height - f.height) > 0.5 else { return }
        panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY, width: size.width, height: size.height), display: true)
    }

    private func place() {
        guard let s = NSScreen.main?.visibleFrame else { return }
        let size = host.fittingSize
        panel.setFrame(NSRect(x: s.midX - size.width / 2, y: s.minY + 28, width: size.width, height: size.height), display: false)
    }

#if DEBUG
    /// The pill drawn on its own, for checking how it looks.
    func snapshot(_ mode: Mode, levels: [Float], dark: Bool, to url: URL) {
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        model.mode = mode; model.levels = levels
        RunLoop.main.run(until: Date() + 0.4); fit(); host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date() + 0.2)
        let r = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: r)
        try? r.representation(using: .png, properties: [:])!.write(to: url)
    }
#endif

    fileprivate struct PulsingDot: View {
        @State private var pulse = false
        var body: some View {
            ZStack {
                Circle()
                    .fill(.red.opacity(0.28))
                    .frame(width: 13, height: 13)
                    .scaleEffect(pulse ? 1.18 : 0.75)
                    .opacity(pulse ? 0.15 : 0.7)
                Circle()
                    .fill(.red)
                    .frame(width: 7.5, height: 7.5)
            }
            .animation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = true }
        }
    }

    fileprivate struct Pill: View {
        @ObservedObject var model: Model
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 9) {
                switch model.mode {
                case .starting:
                    ProgressView().controlSize(.mini)
                    Text("Starting…")
                        .foregroundStyle(.secondary)
                case let .listening(preview, typing):
                    PulsingDot()
                    HStack(spacing: 2) {
                        ForEach(model.levels.indices, id: \.self) { i in
                            let h = 3.5 + CGFloat(model.levels[i]) * 14.5
                            Capsule()
                                .fill(barColor(typing: typing, level: model.levels[i]))
                                .frame(width: 2.5, height: h)
                        }
                    }
                    .frame(height: 18)
                    .animation(.easeOut(duration: 0.09), value: model.levels)

                    if !preview.isEmpty {
                        Text(preview)
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: 260, alignment: .leading)
                    } else if typing {
                        HStack(spacing: 4) {
                            Image(systemName: "keyboard")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("Typing")
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    } else {
                        Text("Listening")
                            .foregroundStyle(.secondary)
                    }

                    if hovering, let onStop = model.onStop {
                        Button(action: onStop) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 19, height: 19)
                                .background(Circle().fill(Color.red.opacity(0.88)))
                        }
                        .buttonStyle(.plain)
                        .help("Stop Dictation")
                        .transition(.scale.combined(with: .opacity))
                    }
                case .finishing:
                    ProgressView().controlSize(.mini)
                    Text("Finishing…")
                        .foregroundStyle(.secondary)
                case let .warning(text):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(text)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 13)
            .frame(minWidth: 126, minHeight: 36, maxHeight: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.75))
            .padding(4)
            .fixedSize()
            .onHover { over in
                withAnimation(.easeInOut(duration: 0.14)) { hovering = over }
                model.onLayoutChange?()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
        }

        private func barColor(typing: Bool, level: Float) -> Color {
            if typing { return .primary.opacity(0.32) }
            return level > 0.28 ? Color.red.opacity(0.82) : Color.primary.opacity(0.65)
        }

        private var label: String {
            switch model.mode {
            case .starting: "Interject is starting"
            case let .listening(preview, typing):
                if !preview.isEmpty { "Interject is listening: \(preview)" }
                else if typing { "Interject is waiting while you type" }
                else { "Interject is listening" }
            case .finishing: "Interject is finishing"
            case let .warning(t): t
            }
        }
    }
}
