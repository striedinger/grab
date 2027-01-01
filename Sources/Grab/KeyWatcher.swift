import AppKit
import Carbon.HIToolbox

/// Notices shortcuts while recording. Ordinary typing is dropped right here and never stored
/// or passed on, and macOS itself hides everything typed into password fields.
final class KeyWatcher {
    static var allowed: Bool { CGPreflightListenEventAccess() }
    private let onPress: (String) -> Void
    private var tap: CFMachPort?, source: CFRunLoopSource?

    init?(_ f: @escaping (String) -> Void) {
        onPress = f
        guard Self.allowed, let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, type, e, me in
            Unmanaged<KeyWatcher>.fromOpaque(me!).takeUnretainedValue().saw(type, e)
            return Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        tap = t; source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    private func saw(_ type: CGEventType, _ e: CGEvent) {
        if type == .tapDisabledByTimeout { if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }; return }
        guard type == .keyDown, !IsSecureEventInputEnabled(), e.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
        if let s = Self.name(code: Int(e.getIntegerValueField(.keyboardEventKeycode)), e.flags) { onPress(s) }
    }
    func stop() {
        guard let t = tap else { return }
        CGEvent.tapEnable(tap: t, enable: false); CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes); CFMachPortInvalidate(t)
        tap = nil
    }

    /// Keys that show what is happening and say nothing about what is typed.
    private static let plain: Set<Int> = [kVK_Escape, kVK_Return, kVK_Tab, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
    private static let editing: Set<Int> = [kVK_Delete, kVK_ForwardDelete]
    /// Nil for anything that could be typing: letters, numbers, and ⌥ or ⇧ with them.
    static func name(code: Int, _ f: CGEventFlags) -> String? {
        let mods = (f.contains(.maskCommand) ? cmdKey : 0) | (f.contains(.maskControl) ? controlKey : 0) | (f.contains(.maskAlternate) ? optionKey : 0) | (f.contains(.maskShift) ? shiftKey : 0)
        guard mods & (cmdKey | controlKey) != 0 || plain.contains(code) || mods & optionKey != 0 && editing.contains(code) else { return nil }
        // This app's own shortcuts are not part of what is being shown.
        if code == Settings.keyCode, mods == Settings.keyMods || code == kVK_ANSI_M && mods == controlKey | optionKey { return nil }
        return HotKey.describe(code: code, mods: mods)
    }
}
