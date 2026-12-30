import AppKit
import Carbon

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey | cmdKey), key: "S")

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option) else { return nil }
        let specials = [UInt16(kVK_Space): "␣", UInt16(kVK_Return): "↩", UInt16(kVK_Delete): "⌫",
                        UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
                        UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
                        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3",
                        UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6",
                        UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9",
                        UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12"]
        let raw = event.charactersIgnoringModifiers?.uppercased() ?? ""
        let printable = raw.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(.punctuationCharacters).contains($0) }
        guard let key = specials[event.keyCode] ?? (!raw.isEmpty && printable ? raw : nil) else { return nil }
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, key: key)
    }

    var label: String {
        let flags = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return flags.compactMap { modifiers & UInt32($0.0) != 0 ? $0.1 : nil }.joined() + key
    }
}

final class GlobalHotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var pressed = false
    private var lastEvent = 0.0
    var action: (() -> Void)?

    init() {
        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<GlobalHotKey>.fromOpaque(pointer).takeUnretainedValue()
            return hotkey.receive(event)
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }

    func register(_ shortcut: Shortcut?) -> OSStatus {
        if let reference { UnregisterEventHotKey(reference); self.reference = nil }
        pressed = false
        guard let shortcut else { return noErr }
        guard handler != nil else { return OSStatus(eventNotHandledErr) }
        let identifier = EventHotKeyID(signature: 0x41555342, id: 1)
        return RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, identifier,
                                   GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference)
    }

    private func receive(_ event: EventRef) -> OSStatus {
        var identifier = EventHotKeyID()
        let code = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                     nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        guard code == noErr && identifier.signature == 0x41555342 && identifier.id == 1 else {
            return OSStatus(eventNotHandledErr)
        }
        if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
            pressed = false
        } else if !pressed {
            pressed = true
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastEvent > 0.35 {
                lastEvent = now
                action?()
            }
        }
        return noErr
    }
}
