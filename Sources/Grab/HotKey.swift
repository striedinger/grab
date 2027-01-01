import AppKit
import Carbon.HIToolbox

/// Global hotkey through Carbon: reports press and release, and needs no
/// Accessibility permission.
final class HotKey {
    var onPress: () -> Void = {}, onRelease: () -> Void = {}
    private var ref: EventHotKeyRef?, handler: EventHandlerRef?
    private let id: UInt32

    init(id: UInt32) {
        self.id = id
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, e, me in
            let k = Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue()
            var hit = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hit)
            guard hit.id == k.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(e) == UInt32(kEventHotKeyPressed) { k.onPress() } else { k.onRelease() }
            return noErr
        }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    @discardableResult func register(code: Int, mods: Int) -> Bool {
        unregister()
        return RegisterEventHotKey(UInt32(code), UInt32(mods), EventHotKeyID(signature: 0x7363_7274, id: id),
                                   GetApplicationEventTarget(), 0, &ref) == noErr
    }
    func unregister() { if let r = ref { UnregisterEventHotKey(r); ref = nil } }

    static func carbon(_ f: NSEvent.ModifierFlags) -> Int {
        (f.contains(.command) ? cmdKey : 0) | (f.contains(.shift) ? shiftKey : 0)
            | (f.contains(.option) ? optionKey : 0) | (f.contains(.control) ? controlKey : 0)
    }
    static func describe(code: Int, mods: Int) -> String {
        var s = ""
        if mods & controlKey != 0 { s += "⌃" }
        if mods & optionKey != 0 { s += "⌥" }
        if mods & shiftKey != 0 { s += "⇧" }
        if mods & cmdKey != 0 { s += "⌘" }
        return s + keyName(code)
    }
    static func keyName(_ code: Int) -> String {
        if let n = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "esc", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
                    kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"][code] { return n }
        guard let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        var dead: UInt32 = 0, chars = [UniChar](repeating: 0, count: 4), n = 0
        data.withUnsafeBytes { b in
            _ = UCKeyTranslate(b.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                               UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &n, &chars)
        }
        return String(utf16CodeUnits: chars, count: n).uppercased()
    }
}
