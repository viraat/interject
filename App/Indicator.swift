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

    fileprivate final class Model: ObservableObject {
        @Published var mode = Mode.listening(preview: "", typing: false)
        @Published var levels = [Float](repeating: 0, count: 5)
    }
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let model = Model()
    private let panel: Panel
    private let host: NSHostingView<Pill>

    init() {
        host = NSHostingView(rootView: Pill(model: model))
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 36), styleMask: [.borderless, .nonactivatingPanel],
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

    func hide() { panel.orderOut(nil); model.levels = model.levels.map { _ in 0 } }

    /// Microphone loudness, 0 to 1, about ten times a second.
    func level(_ v: Float) {
        guard panel.isVisible, case .listening = model.mode else { return }
        model.levels = Array(model.levels.dropFirst()) + [v]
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
            Circle().fill(.red).frame(width: 8, height: 8).opacity(pulse ? 0.4 : 1)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
        }
    }

    fileprivate struct Pill: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: 8) {
                switch model.mode {
                case .starting:
                    ProgressView().controlSize(.mini)
                    Text("Starting…")
                case let .listening(preview, typing):
                    PulsingDot()
                    HStack(spacing: 2) {
                        ForEach(model.levels.indices, id: \.self) { i in
                            Capsule().fill(.primary.opacity(typing ? 0.35 : 0.75))
                                .frame(width: 3, height: 4 + CGFloat(model.levels[i]) * 14)
                        }
                    }
                    .frame(height: 18)
                    .animation(.easeOut(duration: 0.1), value: model.levels)
                    if !preview.isEmpty {
                        Text(preview)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: 240, alignment: .leading)
                    } else if typing {
                        HStack(spacing: 4) {
                            Image(systemName: "keyboard").font(.system(size: 11))
                            Text("Typing")
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        Text("Listening")
                    }
                case .finishing:
                    ProgressView().controlSize(.mini)
                    Text("Finishing")
                case let .warning(text):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(text).lineLimit(1)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 14)
            .frame(minWidth: 118, minHeight: 34, maxHeight: 34)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
            .padding(1)
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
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
