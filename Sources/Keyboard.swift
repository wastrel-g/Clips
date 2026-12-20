import AppKit
import ApplicationServices
import Carbon.HIToolbox

extension NSEvent.ModifierFlags {
    var keyMods: Set<KeyMod> {
        var result = Set<KeyMod>()
        if contains(.command) { result.insert(.command) }
        if contains(.option) { result.insert(.option) }
        if contains(.control) { result.insert(.control) }
        if contains(.shift) { result.insert(.shift) }
        return result
    }
    var carbon: UInt32 {
        var result: UInt32 = 0
        if contains(.command) { result |= KeyChord.cmd }
        if contains(.option) { result |= KeyChord.opt }
        if contains(.control) { result |= KeyChord.ctrl }
        if contains(.shift) { result |= KeyChord.shift }
        return result
    }
}

extension KeyChord {
    var modifiers: NSEvent.ModifierFlags {
        var value: NSEvent.ModifierFlags = []
        if flags & Self.cmd != 0 { value.insert(.command) }
        if flags & Self.opt != 0 { value.insert(.option) }
        if flags & Self.ctrl != 0 { value.insert(.control) }
        if flags & Self.shift != 0 { value.insert(.shift) }
        return value
    }
    var keyName: String {
        let normal = [
            "A", "S", "D", "F", "H", "G", "Z", "X", "C", "V", "§", "B", "Q", "W", "E", "R",
            "Y", "T", "1", "2", "3", "4", "6", "5", "=", "9", "7", "-", "8", "0", "]", "O", "U", "[", "I", "P",
            "↩", "L", "J", "'", "K", ";", "\\", ",", "/", "N", "M", ".", "⇥", "Space", "\u{0060}", "⌫",
        ]
        if code < normal.count { return normal[Int(code)] }
        let symbols: [UInt32: String] = [
            53: "⎋", 65: ".", 67: "*", 69: "+", 75: "/", 76: "⌤", 78: "-", 81: "=",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return symbols[code] ?? "#\(code)"
    }
    var label: String {
        var result = ""
        if flags & Self.ctrl != 0 { result += "⌃" }
        if flags & Self.opt != 0 { result += "⌥" }
        if flags & Self.shift != 0 { result += "⇧" }
        if flags & Self.cmd != 0 { result += "⌘" }
        return result + keyName
    }
}

@MainActor
final class HotKeys {
    private static let signature: OSType = 0x4350_5331
    private var handler: EventHandlerRef?
    private var registered = [String: (id: UInt32, ref: EventHotKeyRef, chord: KeyChord)]()
    private var sequence: UInt32 = 0
    var callback: ((String) -> Void)?
    var duringRecording: ((KeyChord) -> Void)?
    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, user in
                guard let user, let event else { return OSStatus(eventNotHandledErr) }
                var value = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &value)
                guard status == noErr, value.signature == 0x4350_5331 else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<HotKeys>.fromOpaque(user).takeUnretainedValue()
                let id = value.id
                DispatchQueue.main.async { owner.pressed(id) }
                return noErr
            }, 1, &spec, ptr, &handler)
    }
    private func pressed(_ id: UInt32) {
        guard let entry = registered.first(where: { $0.value.id == id }) else { return }
        if let duringRecording { duringRecording(entry.value.chord) } else { callback?(entry.key) }
    }
    func isActive(_ action: String) -> Bool { registered[action] != nil }
    func assign(_ action: String, _ chord: KeyChord?) throws {
        if registered[action]?.chord == chord { return }
        if let chord {
            guard chord.code < 128, chord.flags & (KeyChord.cmd | KeyChord.ctrl | KeyChord.opt) != 0 else {
                throw Issue.shortcut
            }
            if registered.contains(where: { $0.key != action && $0.value.chord == chord }) { throw Issue.duplicate }
            var ref: EventHotKeyRef?
            sequence &+= 1
            let id = EventHotKeyID(signature: Self.signature, id: sequence)
            guard handler != nil,
                RegisterEventHotKey(chord.code, chord.flags, id, GetApplicationEventTarget(), 0, &ref) == noErr,
                let ref
            else { throw Issue.shortcut }
            if let old = registered[action] { UnregisterEventHotKey(old.ref) }
            registered[action] = (sequence, ref, chord)
        } else if let old = registered.removeValue(forKey: action) {
            UnregisterEventHotKey(old.ref)
        }
    }
    func invalidate() {
        for entry in registered.values { UnregisterEventHotKey(entry.ref) }
        registered.removeAll()
        duringRecording = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}

enum PasteTarget {
    // On macOS 27.3 a positive general trust check can cover just one application.
    static func allowsPaste(
        in bundleID: String?, check: (CFDictionary?) -> Bool = AXIsProcessTrustedWithOptions
    ) -> Bool {
        guard #available(macOS 27.3, *) else { return check(nil) }
        let target = bundleID ?? (kAXTrustedCheckTargetAllApplications as String)
        return check([kAXTrustedCheckOptionTargetBundleIdentifier as String: target] as CFDictionary)
    }

    @MainActor static func canPaste(to pid: pid_t?) -> Bool {
        guard let pid, pid > 0 else { return false }
        if pid == getpid() { return true }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        return allowsPaste(in: app.bundleIdentifier)
    }

    // Resolve the shortcut under the Command layer (including Command-QWERTY layouts).
    @MainActor static func pasteKeyCode() -> CGKeyCode {
        let fallback = CGKeyCode(kVK_ANSI_V)
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        return withExtendedLifetime((source, data)) {
            guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
                let start = CFDataGetBytePtr(data)
            else { return fallback }
            let layout = UnsafeRawPointer(start).assumingMemoryBound(to: UCKeyboardLayout.self)
            let hardware = UInt32(LMGetKbdType())
            for key in [fallback] + Array(CGKeyCode(0)...CGKeyCode(50)) {
                var dead: UInt32 = 0
                var count = 0
                var output = [UniChar](repeating: 0, count: 4)
                let err = UCKeyTranslate(
                    layout, key, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), hardware,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &output)
                if err == noErr, count == 1, output[0] == 118 || output[0] == 86 { return key }
            }
            return fallback
        }
    }

    @MainActor static func send(pid: pid_t, cursor: Int?, length: Int, board: NSPasteboard, expected: Int) -> Bool {
        guard board.changeCount == expected else { return false }
        if pid == getpid() {
            guard NSApp.isActive, let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else {
                return false
            }
            let start = text.selectedRange().location
            guard start != NSNotFound else { return false }
            text.paste(nil)
            if let cursor, cursor < length, text.selectedRange().location == start + length {
                text.setSelectedRange(NSRange(location: start + cursor, length: 0))
            }
            return true
        }
        let key = pasteKeyCode()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, canPaste(to: pid),
            let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        let focus = cursor == nil ? nil : selection(pid)
        guard board.changeCount == expected, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        if let offset = cursor, offset < length, let (element, range) = focus {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                    let (current, after) = selection(pid), CFEqual(element, current),
                    after.length == 0, after.location == range.location + length
                else { return }
                var caret = CFRange(location: range.location + offset, length: 0)
                guard let value = AXValueCreate(.cfRange, &caret) else { return }
                AXUIElementSetAttributeValue(current, kAXSelectedTextRangeAttribute as CFString, value)
            }
        }
        return true
    }
    private static func selection(_ pid: pid_t) -> (AXUIElement, CFRange)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &object) == .success,
            let object, CFGetTypeID(object) == AXUIElementGetTypeID()
        else { return nil }
        let element = object as! AXUIElement
        var info: CFTypeRef?
        var range = CFRange(location: 0, length: 0)
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &info) == .success,
            let info, CFGetTypeID(info) == AXValueGetTypeID(),
            AXValueGetValue(info as! AXValue, .cfRange, &range), range.location >= 0
        else { return nil }
        return (element, range)
    }
}
