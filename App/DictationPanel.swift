import AppKit
import InterjectCore

/// The floating box. It takes the keyboard without activating the app, so the app being dictated into stays in front.
final class DictationPanel: NSPanel, NSTextViewDelegate, NSWindowDelegate {
    var onFinish: (() -> Void)?, onDiscard: (() -> Void)?
    /// The user typed at this moment (system uptime), and speech before it belongs ahead of what they typed.
    var onCut: ((TimeInterval) -> Void)?
    private(set) var document = TranscriptDocument()

    private let textView = NSTextView(usingTextLayoutManager: false)
    private let dot = NSView(), status = NSTextField(labelWithString: ""), hint = NSTextField(labelWithString: "")
    private var applying = false
    private var followUps: [TranscriptDocument.Edit] = []
    private var waiting: [LiveSession.Event] = []   // speech held back while an input method is composing
    private var runTimer: Timer?
    private var parked: Int?   // the caret, held behind newly spoken words so a half-typed word stays whole

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 580, height: 190),
                   styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        minSize = NSSize(width: 360, height: 130)
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }

        textView.delegate = self
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 17)
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 6)
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Dictation")

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        for l in [status, hint] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor; l.lineBreakMode = .byTruncatingTail }
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        contentView = back
        for v in [scroll, dot, status, hint] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: back.topAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: back.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -6),
            dot.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 16), dot.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
            status.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            status.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -10),
            hint.leadingAnchor.constraint(greaterThanOrEqualTo: status.trailingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -16), hint.centerYAnchor.constraint(equalTo: status.centerYAnchor),
        ])
        if !setFrameUsingName("DictationPanel"), let s = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: s.midX - frame.width / 2, y: s.minY + 90))
        }
        setFrameAutosaveName("DictationPanel")
    }

    override var canBecomeKey: Bool { true }

    func begin(_ new: TranscriptDocument, hint: String) {
        document = new
        waiting = []; followUps = []; parked = nil
        applying = true; textView.string = ""; applying = false
        textView.undoManager?.removeAllActions()
        textView.isEditable = true
        self.hint.stringValue = hint
        makeKeyAndOrderFront(nil)
        makeFirstResponder(textView)
    }

    func show(status s: String, color: NSColor) {
        status.stringValue = s
        status.toolTip = s
        effectiveAppearance.performAsCurrentDrawingAppearance { dot.layer?.backgroundColor = color.cgColor }
    }

    func freeze() { releaseWaiting(); textView.isEditable = false }

    // MARK: Speech

    func receive(_ e: LiveSession.Event) {
        if textView.hasMarkedText() { waiting.append(e); return }
        releaseWaiting()
        take(e)
    }

    private func releaseWaiting() { let w = waiting; waiting = []; w.forEach(take) }

    private func take(_ e: LiveSession.Event) {
        switch e {
        case let .began(id): document.beginSegment(id)
        case let .partial(id, text, n): apply(document.update(id, text: text, stableWords: n))
        case let .final(id, text, joins): apply(document.finish(id, text: text, joinsNext: joins))
        case .speaking, .failed: break
        }
    }

    private func apply(_ edits: [TranscriptDocument.Edit]) {
        defer { colour() }
        guard !edits.isEmpty, let storage = textView.textStorage else { return }
        applying = true
        var sel = textView.selectedRange()
        let follows = NSMaxRange(sel) >= storage.length
        for e in edits {
            storage.replaceCharacters(in: e.range, with: e.text)
            let end = NSMaxRange(e.range), delta = (e.text as NSString).length - e.range.length
            func moved(_ p: Int) -> Int {
                if p == end, e.range.length == 0, document.isTyping || sel.length > 0 {   // speech lands after the caret
                    if sel.length == 0 { parked = p }
                    return p
                }
                return p >= end ? p + delta : min(p, e.range.location + (e.text as NSString).length)
            }
            let a = moved(sel.location), b = moved(NSMaxRange(sel))
            sel = NSRange(location: a, length: max(0, b - a))
        }
        if parked != nil { parked = sel.location }
        textView.setSelectedRange(sel)
        textView.undoManager?.removeAllActions()   // older undo steps hold ranges that speech has since moved
        applying = false
        assert(textView.string == document.text)
        if follows { textView.scrollToEndOfDocument(nil) }
    }

    private func colour() {
        guard let s = textView.textStorage else { return }
        s.beginEditing()
        s.setAttributes([.font: textView.font!, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: s.length))
        for r in document.tentativeRanges where NSMaxRange(r) <= s.length { s.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r) }
        s.endEditing()
    }

    // MARK: Typing

    func textView(_ v: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard !applying, let strings = replacementStrings else { return true }
        guard ranges.count == 1, let text = strings.first else { NSSound.beep(); return false }
        let range = ranges[0].rangeValue
        if !v.hasMarkedText() {
            let spaced = document.spaced(text, at: range)
            if spaced != text { v.insertText(spaced, replacementRange: range); return false }
        }
        let r = document.userEdit(range, with: text)
        followUps += r.edits
        if parked == range.location, range.length == 0 { parked = range.location + (text as NSString).length } else { parked = nil }
        if r.cutsSpeech {
            // The event's own time is the most exact, but text can also arrive without a keystroke.
            let now = ProcessInfo.processInfo.systemUptime, e = NSApp.currentEvent
            onCut?(e?.type == .keyDown && now - e!.timestamp < 1 ? e!.timestamp : now)
        }
        runTimer?.invalidate()
        runTimer = .scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in self?.typingPaused() }
        return true
    }

    private func typingPaused() {
        document.endTypingRun()
        if let p = parked, textView.selectedRange() == NSRange(location: p, length: 0), !textView.hasMarkedText() {
            textView.setSelectedRange(NSRange(location: document.dictationPoint, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        parked = nil
    }

    func textDidChange(_ n: Notification) {
        guard !applying, !textView.hasMarkedText() else { return }
        let f = followUps; followUps = []
        apply(f)
        releaseWaiting()
    }

    func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(cancelOperation(_:)) { onDiscard?(); return true }
        return false
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, e.keyCode == 36 || e.keyCode == 76 { onFinish?(); return true }
        return super.performKeyEquivalent(with: e)
    }
}
