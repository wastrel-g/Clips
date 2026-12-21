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
    @MainActor var validForRegistration: Bool {
        guard code < 128, flags & (Self.cmd | Self.ctrl | Self.opt) != 0,
            flags & ~(Self.cmd | Self.ctrl | Self.opt | Self.shift) == 0
        else { return false }
        if flags == Self.cmd
            && (code == PasteTarget.pasteKeyCode() || [8, 9, 12, 48, 49].contains(code) || commandSymbol() == "C")
        {
            return false
        }
        return !(flags == (Self.cmd | Self.opt) && code == 53)
    }

    @MainActor var reservedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let rows = list?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        return rows.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true
                && $0[kHISymbolicHotKeyCode as String] as? UInt32 == code
                && $0[kHISymbolicHotKeyModifiers as String] as? UInt32 == flags
        }
    }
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
            "↩", "L", "J", "'", "K", ";", "\\", ",", "/", "N", "M", ".", "⇥", tr("space"), "\u{0060}", "⌫",
        ]
        if code < 48, code != 36, Thread.isMainThread, let symbol = commandSymbol() { return symbol }
        if code < normal.count { return normal[Int(code)] }
        let keypad: [UInt32: String] = [
            65: ".", 67: "×", 69: "+", 71: tr("clear"), 75: "/", 76: "↩", 78: "−", 81: "=", 82: "0", 83: "1", 84: "2",
            85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
        ]
        if let key = keypad[code] { return tr("num") + key }
        let symbols: [UInt32: String] = [
            53: "⎋", 64: "F17", 79: "F18", 80: "F19", 90: "F20", 106: "F16", 114: "?", 93: "¥", 94: "_", 95: ",",
            102: "英数", 104: "かな",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return symbols[code] ?? "#\(code)"
    }
    private func commandSymbol() -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        return withExtendedLifetime((source, data)) {
            guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size, let bytes = CFDataGetBytePtr(data)
            else { return nil }
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            var dead: UInt32 = 0
            var count = 0
            var out = [UniChar](repeating: 0, count: 4)
            let result = UCKeyTranslate(
                layout, UInt16(code), UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &out)
            guard result == noErr, count > 0, out[0] > 32 else { return nil }
            return String(utf16CodeUnits: out, count: count).uppercased()
        }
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
    private var heldKeys = Set<UInt32>()
    var callback: ((String) -> Void)?
    var duringRecording: ((KeyChord) -> Void)?
    init() {
        var spec = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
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
                let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
                DispatchQueue.main.async { owner.handle(id, released: released) }
                return noErr
            }, spec.count, &spec, ptr, &handler)
    }
    private func handle(_ id: UInt32, released: Bool) {
        if released {
            heldKeys.remove(id)
            return
        }
        guard let entry = registered.first(where: { $0.value.id == id }) else { return }
        // A held global shortcut must not pour the entire queue into one field.
        if entry.key == "nextPaste" || entry.key == "cycle" || entry.key.hasPrefix("snippet.") {
            guard heldKeys.insert(id).inserted else { return }
        }
        if let duringRecording { duringRecording(entry.value.chord) } else { callback?(entry.key) }
    }
    func isActive(_ action: String) -> Bool { registered[action] != nil }
    func retain(_ wanted: [String: KeyChord]) {
        let stale = registered.compactMap { action, value in
            wanted[action] == value.chord && value.chord.validForRegistration ? nil : action
        }
        for action in stale { try? assign(action, nil) }
    }
    func assign(_ action: String, _ chord: KeyChord?) throws {
        if registered[action]?.chord == chord { return }
        if let chord {
            guard chord.validForRegistration, !chord.reservedBySystem else {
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
            if let old = registered[action] {
                heldKeys.remove(old.id)
                UnregisterEventHotKey(old.ref)
            }
            registered[action] = (sequence, ref, chord)
        } else if let old = registered.removeValue(forKey: action) {
            heldKeys.remove(old.id)
            UnregisterEventHotKey(old.ref)
        }
    }
    func invalidate() {
        for entry in registered.values { UnregisterEventHotKey(entry.ref) }
        registered.removeAll()
        heldKeys.removeAll()
        duringRecording = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}

enum PasteTarget {
    // Posting Command-V is not an acknowledgement. Only check a bounded
    // plain-text insertion at an empty selection in an ordinary text area.
    // Never request AXValue, the document, or text outside the new range.
    struct Insertion {
        let start: Int
        let before: Int
        let text: String

        init?(payload: Payload, selection: CFRange, count: Int) {
            guard !payload.concealed, !payload.remote, payload.items.count == 1, payload.items[0].count == 1,
                let part = payload.items[0].first, part.type == BoardType.string.rawValue,
                (1...4096).contains(part.bytes.count), let text = String(data: part.bytes, encoding: .utf8),
                selection.length == 0, selection.location >= 0, selection.location <= count,
                count <= Int.max - text.utf16.count
            else { return nil }
            start = selection.location
            before = count
            self.text = text
        }

        func matches(selection: CFRange, count: Int, read: (CFRange) -> String?) -> Bool {
            let length = text.utf16.count
            guard count == before + length, selection.length == 0, selection.location == start + length,
                let inserted = read(CFRange(location: start, length: length))
            else { return false }
            return text.utf8.elementsEqual(inserted.utf8)
        }
    }

    @MainActor
    struct Receipt {
        private let element: AXUIElement
        private let insertion: Insertion

        private static func position(_ element: AXUIElement) -> (CFRange, Int)? {
            let names = [kAXRoleAttribute, kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute]
            var raw: CFArray?
            guard AXUIElementSetMessagingTimeout(element, 0.04) == .success,
                AXUIElementCopyMultipleAttributeValues(element, names as CFArray, .stopOnError, &raw) == .success,
                let values = raw as? [AnyObject], values.count == 3, values[0] as? String == kAXTextAreaRole,
                CFGetTypeID(values[1]) == AXValueGetTypeID(), let count = values[2] as? NSNumber
            else { return nil }
            var range = CFRange()
            guard AXValueGetValue(values[1] as! AXValue, .cfRange, &range) else { return nil }
            var subrole: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) {
            case .noValue, .attributeUnsupported: break
            case .success:
                guard let role = subrole as? String, role != kAXSecureTextFieldSubrole else { return nil }
            default: return nil
            }
            return (range, count.intValue)
        }

        init?(pid: pid_t, payload: Payload) {
            guard let element = PasteTarget.focusedElement(pid), let (range, count) = Self.position(element),
                let insertion = Insertion(payload: payload, selection: range, count: count)
            else { return nil }
            self.element = element
            self.insertion = insertion
        }

        func confirmed(in pid: pid_t) -> Bool {
            guard let current = PasteTarget.focusedElement(pid), CFEqual(current, element),
                let (range, count) = Self.position(element)
            else { return false }
            return insertion.matches(selection: range, count: count) { inserted in
                var span = inserted
                var result: CFTypeRef?
                guard let requested = AXValueCreate(.cfRange, &span),
                    AXUIElementCopyParameterizedAttributeValue(
                        element, kAXStringForRangeParameterizedAttribute as CFString, requested, &result) == .success
                else { return nil }
                return result as? String
            }
        }
    }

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

    @MainActor static func pasteLocally(
        in text: NSTextView, expectedText: String?, cursor: Int?,
        perform: @MainActor (NSTextView) -> Void = { $0.paste(nil) }
    ) -> Bool {
        guard text.isEditable else { return false }
        let selection = text.selectedRange()
        // NSTextView.string can bridge its mutable backing store. Compute the expected
        // result before paste can shorten it, while the selection still refers to this text.
        let original = text.string as NSString
        guard selection.location != NSNotFound, selection.location >= 0, selection.length >= 0,
            selection.location <= original.length, selection.length <= original.length - selection.location
        else { return false }
        let result = expectedText.map { original.replacingCharacters(in: selection, with: $0) }
        let changing = result != (original as String)
        perform(text)
        guard changing, let expectedText, !expectedText.isEmpty, let result, text.string == result else { return false }
        if let cursor, cursor >= 0, cursor < expectedText.utf16.count,
            text.selectedRange().location == selection.location + expectedText.utf16.count
        {
            text.setSelectedRange(NSRange(location: selection.location + cursor, length: 0))
        }
        return true
    }

    @MainActor static func send(
        pid: pid_t, cursor: Int?, length: Int, board: NSPasteboard, expected: Int, expectedText: String? = nil
    ) -> Bool {
        guard board.changeCount == expected else { return false }
        if pid == getpid() {
            guard NSApp.isActive, let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else {
                return false
            }
            return pasteLocally(in: text, expectedText: expectedText, cursor: cursor) && board.changeCount == expected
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
    @MainActor static func focusedElement(_ pid: pid_t?) -> AXUIElement? {
        guard let pid, pid != getpid(), canPaste(to: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &object) == .success,
            let object, CFGetTypeID(object) == AXUIElementGetTypeID()
        else { return nil }
        return object as! AXUIElement?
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
