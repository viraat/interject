import AppKit
import Carbon

// UCKeyTranslate takes the Carbon modifier bits shifted down by one byte.
func layoutCharacter(_ code: UInt32, modifiers: UInt32 = 0) -> String? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    return withExtendedLifetime(source) {
        let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue())!
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        guard UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), modifiers >> 8,
                             UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                             &state, chars.count, &length, &chars) == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }
}

struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let standard = KeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey))
    private static let functions = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]
    private static let modifiers: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]

    var display: String {
        let prefix = Self.modifiers.compactMap { carbonModifiers & UInt32($0.1) != 0 ? $0.2 : nil }.joined()
        let code = Int(keyCode)
        if let index = Self.functions.firstIndex(of: code) { return prefix + "F\(index + 1)" }
        let names = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋",
                     kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                     kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
                     kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤"]
        if let name = names[code] { return prefix + name }
        let label = keyCode < 128 ? layoutCharacter(keyCode)?.uppercased() : nil
        return prefix + (label ?? "Key \(code)")
    }
}

extension KeyCombo {
    init?(event: NSEvent) {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        let flags = event.modifierFlags
        guard !flags.intersection([.command, .control, .option]).isEmpty ||
                Self.functions.contains(Int(event.keyCode)) else { return nil }
        keyCode = UInt32(event.keyCode)
        carbonModifiers = Self.modifiers.reduce(0) { flags.contains($1.0) ? $0 | UInt32($1.1) : $0 }
    }
}

final class HotKey {
    private static let signature: OSType = 0x44494354 // DICT
    private static var nextID: UInt32 = 0
    private var registration: EventHotKeyRef?
    private var listener: EventHandlerRef?
    private let id: UInt32
    private let handler: () -> Void

    init?(_ combo: KeyCombo, handler: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        Self.nextID &+= 1
        id = Self.nextID
        self.handler = handler
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            var key = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == HotKey.signature else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            guard owner.id == key.id else { return OSStatus(eventNotHandledErr) }
            owner.handler()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &listener)
        guard status == noErr,
              RegisterEventHotKey(combo.keyCode, combo.carbonModifiers,
                                  EventHotKeyID(signature: Self.signature, id: id),
                                  target, 0, &registration) == noErr else { return nil }
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let listener { RemoveEventHandler(listener) }
    }
}
