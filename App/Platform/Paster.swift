import AppKit
import Carbon

enum Paster {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    @MainActor
    static func paste(_ text: String, into app: NSRunningApplication?) async -> Bool {
        let board = NSPasteboard.general
        let original = board.changeCount
        // Materialize lazy representations before clearing their owner.
        let saved = (board.pasteboardItems ?? []).map { item in
            let snapshot = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { snapshot.setData(data, forType: type) }
            }
            return snapshot
        }
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        guard board.changeCount == original else { return false }
        board.clearContents()
        guard board.writeObjects([item]) else { return false }
        let ours = board.changeCount

        guard isTrusted, let app, !app.isTerminated else { return false }
        app.activate()
        let deadline = ContinuousClock.now + .seconds(1)
        while NSWorkspace.shared.frontmostApplication != app {
            guard ContinuousClock.now < deadline, !app.isTerminated, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }

        // Command can switch layouts, for example on Dvorak – QWERTY ⌘.
        guard let key = (UInt32(0)..<128).first(where: {
            layoutCharacter($0, modifiers: UInt32(cmdKey))?.lowercased() == "v"
        }),
        let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: false),
        !Task.isCancelled, isTrusted, board.changeCount == ours,
        NSWorkspace.shared.frontmostApplication == app else { return false }

        for event in [down, up] {
            event.flags = .maskCommand
            event.post(tap: .cghidEventTap)
        }
        // Even a cancelled task must give the receiver time to read the clipboard.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { continuation.resume() }
        }
        if board.changeCount == ours {
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
        return true
    }
}
