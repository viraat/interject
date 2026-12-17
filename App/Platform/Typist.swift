import AppKit
import Carbon
import InterjectCore

/// Types into whichever app is in front, and sees the user's keys and clicks on their way there.
///
/// Every event we post is marked. While marked events are on their way, or the weaver is holding a key, the user's own
/// events wait in `queue` and follow in order, so the app receives speech and typing in the order they happened.
/// Nothing the user types is stored beyond that queue and the weaver's short context.
@MainActor final class Typist {
    /// Tells the weaver about a key. Returns true if it must wait; what to do next is then passed to `perform`.
    var onKey: ((Weaver.Key, TimeInterval) -> Bool)?
    /// Keys that always go straight through, such as the dictation shortcut.
    var passes: ((CGEvent) -> Bool)?
    /// Takes the next key press instead of the app, for recording a shortcut.
    var capture: ((NSEvent) -> Void)?

    private static let mark: Int64 = 0x494E_544A
    private var tap: CFMachPort?, loop: CFRunLoopSource?
    private var queue: [CGEvent] = [], told = 0   // the first `told` events are known to the weaver
    private var inFlight = 0, lastPost = 0.0
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .privateState)
        s?.localEventsSuppressionInterval = 0   // by default macOS ignores the real keyboard for a moment after a post
        return s
    }()

    static var isTrusted: Bool { AXIsProcessTrusted() }
    static func requestTrust() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp]
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) }, callback: { _, type, event, me in
            let typist = Unmanaged<Typist>.fromOpaque(me!).takeUnretainedValue()
            return MainActor.assumeIsolated { typist.handle(type, event) } ? Unmanaged.passUnretained(event) : nil
        }, userInfo: me) else { return false }
        tap = port
        loop = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        return true
    }

    func stop() {
        guard let tap else { return }
        told = queue.count; release()
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), loop, .commonModes)
        CFMachPortInvalidate(tap)
        self.tap = nil; loop = nil; inFlight = 0
    }

    func perform(_ outputs: [Weaver.Output]) {
        for o in outputs {
            switch o {
            case let .type(t): type(t)
            case let .action(a): trigger(a)
            case .release: release()
            }
        }
    }

    // MARK: Events on their way to the app

    /// True if the event may go on.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.mark {
            inFlight = max(0, inFlight - 1)
            if inFlight == 0 { DispatchQueue.main.async { [self] in drain() } }
            return true
        }
        if type == .keyDown, let capture, let e = NSEvent(cgEvent: event) { capture(e); return false }
        if passes?(event) == true { return true }
        if queue.isEmpty, inFlight == 0 {
            guard tell(event) else { return true }
            queue = [event.copy()!]; told = 1
        } else {
            queue.append(event.copy()!)
            if told > 0 { _ = tell(event); told += 1 }
        }
        return false
    }

    /// Passes on events that were only waiting for our own text to arrive.
    func drain() {
        if inFlight > 0, ProcessInfo.processInfo.systemUptime - lastPost > 0.5 { inFlight = 0 }   // some never came back
        guard inFlight == 0, told == 0 else { return }
        while told == 0, !queue.isEmpty {
            if tell(queue[0]) { told = 1; while told < queue.count { _ = tell(queue[told]); told += 1 } }
            else { post(queue.removeFirst()) }
        }
    }

    private func release() {
        let go = queue.prefix(told)
        queue.removeFirst(told); told = 0
        go.forEach(post)
    }

    private func tell(_ e: CGEvent) -> Bool {
        guard let k = Self.key(e) else { return false }
        let now = ProcessInfo.processInfo.systemUptime, t = NSEvent(cgEvent: e)?.timestamp ?? now
        return onKey?(k, abs(now - t) < 2 ? t : now) ?? false
    }

    private static func key(_ e: CGEvent) -> Weaver.Key? {
        switch e.type {
        case .leftMouseDown, .rightMouseDown: return .other
        case .keyDown: break
        default: return nil
        }
        if !e.flags.isDisjoint(with: [.maskCommand, .maskControl]) { return .other }
        switch Int(e.getIntegerValueField(.keyboardEventKeycode)) {
        case kVK_Delete: return e.flags.contains(.maskAlternate) ? .wordBackspace : .backspace
        case kVK_Return, kVK_ANSI_KeypadEnter: return .enter
        default: break
        }
        var n = 0, c = [UniChar](repeating: 0, count: 8)
        e.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &n, unicodeString: &c)
        guard n > 0 else { return nil }   // dead keys produce no characters yet
        let t = String(utf16CodeUnits: c, count: n)
        // Arrows, escape, tab and function keys have control or private-use characters.
        return t.unicodeScalars.contains { $0.value < 32 || $0.value == 127 || (0xF700...0xF8FF).contains($0.value) } ? .other : .text(t)
    }

    // MARK: Posting

    private func post(_ e: CGEvent) {
        e.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        inFlight += 1; lastPost = ProcessInfo.processInfo.systemUptime
        e.post(tap: .cghidEventTap)
    }

    private func trigger(_ action: VoiceAction) {
        switch action {
        case .enter: sendKey(CGKeyCode(kVK_Return), flags: [])
        case .shiftEnter: sendKey(CGKeyCode(kVK_Return), flags: .maskShift)
        case .commandEnter: sendKey(CGKeyCode(kVK_Return), flags: .maskCommand)
        case .tab: sendKey(CGKeyCode(kVK_Tab), flags: [])
        case .undo: sendKey(CGKeyCode(kVK_ANSI_Z), flags: .maskCommand)
        case .stopDictation: break   // handled by Dictation
        }
    }

    private func sendKey(_ code: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            post(e)
        }
    }

    private func type(_ text: String) {
        var chunk: [UniChar] = []
        func send() {
            for down in [true, false] where !chunk.isEmpty {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []   // the user may be holding shift
                e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(e)
            }
            chunk = []
        }
        for c in text {   // an event carries at most 20 UTF-16 units
            let u = Array(String(c).utf16)
            if chunk.count + u.count > 20 { send() }
            chunk += u
        }
        send()
    }

    // MARK: Where the caret is

    struct Place { var canType: Bool; var before: String?; var password = false }

    /// Whether typing now would land in a text box. Spoken words must never reach, say, a mail list, where letters are
    /// commands. Apps that do not say what has focus are given the benefit of the doubt.
    func place() -> Place {
        if IsSecureEventInputEnabled() { return Place(canType: false, password: true) }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &v) == .success, let v else { return Place(canType: true) }
        let box = v as! AXUIElement
        AXUIElementSetMessagingTimeout(box, 0.06)
        func get(_ a: String) -> CFTypeRef? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(box, a as CFString, &r) == .success ? r : nil }
        let role = get(kAXRoleAttribute) as? String ?? ""
        let subrole = get(kAXSubroleAttribute) as? String ?? ""
        if subrole == kAXSecureTextFieldSubrole { return Place(canType: false, password: true) }
        if ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role), subrole != kAXSearchFieldSubrole {
            let editable = (get("AXEditable") as? Bool) == true
            var valueSettable = DarwinBoolean(false), rangeSettable = DarwinBoolean(false)
            AXUIElementIsAttributeSettable(box, kAXValueAttribute as CFString, &valueSettable)
            AXUIElementIsAttributeSettable(box, kAXSelectedTextRangeAttribute as CFString, &rangeSettable)
            let text = editable || rangeSettable.boolValue || (valueSettable.boolValue && get(kAXSelectedTextRangeAttribute) != nil)
            if !text, !role.isEmpty, role != kAXUnknownRole { return Place(canType: false) }
        }
        var caret = CFRange(), before: String?
        if let r = get(kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID(), AXValueGetValue(r as! AXValue, .cfRange, &caret) {
            if caret.location == 0 { before = "" } else if caret.location > 0 {
                let n = min(caret.location, 40)
                var want = CFRange(location: caret.location - n, length: n), s: CFTypeRef?
                if let p = AXValueCreate(.cfRange, &want),
                   AXUIElementCopyParameterizedAttributeValue(box, kAXStringForRangeParameterizedAttribute as CFString, p, &s) == .success {
                    before = s as? String
                } else if let full = get(kAXValueAttribute) as? String, full.utf16.count <= 8000, caret.location <= full.utf16.count {
                    let end = full.utf16.index(full.utf16.startIndex, offsetBy: caret.location)
                    let start = full.utf16.index(end, offsetBy: -min(caret.location, 40))
                    before = String(full.utf16[start..<end])
                }
            }
        }
        return Place(canType: true, before: before)
    }
}
