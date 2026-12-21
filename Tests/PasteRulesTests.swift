import AppKit
import CryptoKit

@MainActor
func checkCycleAndRules() throws {
    try checkVerifiedRemoval()
    let board = NSPasteboard.withUniqueName()
    let l = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let p = Preferences()
    let a = try unwrap(l.insert(Payload(text: "A"), prefs: p))
    let b = try unwrap(l.insert(Payload(text: "B"), prefs: p))
    let c = try unwrap(l.insert(Payload(text: "C"), prefs: p))
    try l.setPinned(true, captureID: a, prefs: p)
    let s = try Session(library: l, board: board, defaults: nil, demo: true)
    let panel = SearchPanel(s)
    let chord = KeyChord(code: 9, flags: KeyChord.ctrl | KeyChord.opt)
    try expect(KeyChord.actions.contains { $0.0 == "cycle" } && p.shortcuts["cycle"] == nil, "cycle opt-in")
    try expect(
        !KeyChord(code: 8, flags: KeyChord.cmd).validForRegistration
            && !KeyChord(code: 9, flags: KeyChord.cmd).validForRegistration, "never steal copy or paste")
    let before = board.changeCount
    panel.cyclePress(chord)
    try expect(panel.cycling && panel.selectedItem == .history(c), "newest comes first, independent of pins")
    panel.cyclePress(chord, repeatKey: true)
    try expect(panel.selectedItem == .history(c), "held key suppressed")
    panel.cyclePress(chord)
    panel.cycleFlags(.control)
    try expect(board.changeCount == before && panel.selectedItem == .history(b), "wait for release")
    panel.cycleFlags([])
    panel.cycleFlags([])
    try drain(s)
    try expect(board.string(forType: .string) == "B" && !panel.visible, "exactly one manual write on release")
    var count = board.changeCount
    for _ in 0..<4 { panel.cyclePress(chord) }
    try expect(panel.selectedItem == .history(c), "cycle wraps by copy date")
    try expect(try panel.route(stroke(53)), "Esc handles cycle")
    panel.cycleFlags([])
    panel.cyclePress(chord)
    s.demoDestination = "changed"
    panel.cycleFlags([])
    try drain(s)
    try expect(board.changeCount == count && !panel.visible, "cancel on Esc or focus change")
    panel.cyclePress(chord)
    var writer = BoardMonitor(board)
    try writer.write(Payload(text: "external"), to: board)
    count = board.changeCount
    panel.cycleFlags([])
    try expect(!panel.cycling, "cancel on board change")
    panel.cyclePress(chord)
    s.delete(c)
    try drain(s)
    panel.cycleFlags([])
    try expect(board.changeCount == count && !panel.visible, "cancel after deletion")
    panel.cyclePress(chord)
    s.suspend(Notification(name: NSWorkspace.willSleepNotification))
    panel.cycleFlags([])
    s.resume(Notification(name: NSWorkspace.didWakeNotification))
    s.beginCollection()
    panel.cyclePress(chord)
    try expect(!panel.cycling && board.changeCount == count, "lock and queue suppress switching")
    s.cancelQueue()
    panel.open(.history)
    panel.cyclePress(chord)
    try expect(!panel.cycling && panel.visible, "cannot hijack active search")
    panel.hide()
    let plain = Flavor(BoardType.string.rawValue, Data("test".utf8))
    let rich = Flavor(BoardType.rtf.rawValue, Data("{\\rtf1\\ansi test}".utf8))
    let link = Flavor(BoardType.URL.rawValue, Data("https://example.org/".utf8))
    let markup = Flavor(BoardType.html.rawValue, Data("<code>test</code>".utf8))
    let samples = [
        ("word", [[plain, rich], [plain, rich]]),
        ("browser", [[plain, markup, link]]),
        ("editor", [[plain, rich, markup]]),
        ("messenger", [[plain], [plain, markup]]),
    ]
    for (app, groups) in samples {
        let bundle = "test." + app
        s.demoDestination = bundle
        s.prefs.destinations = [bundle: PasteRule(name: app, style: .plain)]
        let original = Payload(groups, source: "test.source")
        s.add(original)
        try drain(s)
        let clip = try unwrap(s.history.first { $0.digest == original.fingerprint })
        s.select(.history(clip.id), pid: nil)
        try drain(s)
        try expect(
            board.string(forType: .string) == original.text && board.data(forType: .rtf) == nil
                && board.data(forType: .html) == nil, "plain policy for " + app)
        s.select(.history(clip.id), pid: nil, original: true)
        try drain(s)
        try expect(
            board.pasteboardItems?.count == groups.count
                && board.pasteboardItems?.first?.data(forType: BoardType(groups[0][1 < groups[0].count ? 1 : 0].type))
                    != nil,
            "original override " + app)
        s.prefs.destinations?[bundle]?.style = .original
        s.select(.history(clip.id), pid: nil, explicitAction: .plain)
        try drain(s)
        try expect(
            board.string(forType: .string) == original.text && board.data(forType: .rtf) == nil, "plain override")
        s.prefs.destinations?[bundle]?.style = .copy
        try expect(s.pastePlan(nil).manual && !s.pastePlan(nil, choice: .original).manual, "explicit before rule")
        s.prefs.destinations?[bundle]?.enabled = false
        try expect(s.pastePlan(nil).configured == .standard, "disable rule")
        s.prefs.destinations?.removeValue(forKey: bundle)
        try expect(!s.prefs.excludes("test.source") && s.pastePlan(nil).configured == .standard, "source independent")
    }
    s.prefs.thumbnails = false
    s.prefs.ocr = false
    s.demoDestination = "test.other"
    s.prefs.destinations = ["test.other": PasteRule(name: "Other", style: .plain)]
    s.add(Payload([[Flavor(BoardType.png.rawValue, Data([1, 2, 3]))]]))
    try drain(s)
    let binary = try unwrap(s.history.first { $0.kind == .image })
    count = board.changeCount
    s.select(.history(binary.id), pid: nil)
    try drain(s)
    try expect(
        s.message == Issue.noText.errorDescription && board.changeCount == count, "plain does not clobber on failure")
    try s.finish()
}

@MainActor
private func checkVerifiedRemoval() throws {
    let text = "سلام 👩🏽‍💻"
    let selection = CFRange(location: 7, length: 0)
    let count = 10
    let body = Payload(text: text)
    let proof = try unwrap(PasteTarget.Insertion(payload: body, selection: selection, count: count))
    let end = CFRange(location: 7 + text.utf16.count, length: 0)
    let after = count + text.utf16.count
    var reads = 0
    func inserted(_ range: CFRange) -> String? {
        reads += 1
        return range.location == 7 && range.length == text.utf16.count ? text : nil
    }
    try expect(proof.matches(selection: end, count: after, read: inserted) && reads == 1, "read only new UTF-16 range")
    try expect(!proof.matches(selection: end, count: after + 1, read: inserted), "another edit does not count")
    try expect(
        !proof.matches(selection: selection, count: after, read: inserted) && reads == 1, "no read if caret moves")
    try expect(!proof.matches(selection: end, count: after) { _ in nil }, "unsupported ranged read")
    try expect(!proof.matches(selection: end, count: after) { _ in "different" }, "mismatched contents")
    // Use AppKit's own accessibility attributes on a private editor. Never
    // redirect a keyboard event or read a field from a running application.
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 100))
    editor.string = "0123456789"
    editor.setSelectedRange(NSRange(location: 7, length: 0))
    func range() -> CFRange {
        let r = editor.accessibilitySelectedTextRange()
        return CFRange(location: r.location, length: r.length)
    }
    let native = try unwrap(
        PasteTarget.Insertion(payload: body, selection: range(), count: editor.accessibilityNumberOfCharacters()))
    editor.insertText(text, replacementRange: editor.selectedRange())
    try expect(
        native.matches(selection: range(), count: editor.accessibilityNumberOfCharacters()) { span in
            editor.accessibilityString(for: NSRange(location: span.location, length: span.length))
        }, "native editor reports the exact range of a mixed-direction insertion")
    var remote = body
    remote.remote = true
    let rich = Payload([body.items[0] + [Flavor(BoardType.html.rawValue, Data("<p>x</p>".utf8))]])
    for value in [
        remote, rich, Payload(text: text, concealed: true), Payload(text: String(repeating: "a", count: 4097)),
    ] {
        try expect(PasteTarget.Insertion(payload: value, selection: selection, count: count) == nil, "no AX proof")
    }
    try expect(
        PasteTarget.Insertion(payload: body, selection: CFRange(location: 7, length: 1), count: count) == nil,
        "do not replace or inspect a selection")
    let board = NSPasteboard.withUniqueName()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Undo-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("undo.sqlite")
    let lib = try Library(Vault(url: file, key: SymmetricKey(size: .bits256)))
    let id = try unwrap(lib.insert(body, prefs: Preferences()))
    let s = try Session(library: lib, board: board, defaults: nil, demo: true)
    defer { try? s.finish() }
    s.prefs.automatic = true
    s.demoDestination = "org.example.Test"
    let panel = SearchPanel(s)
    let attempt = try unwrap(s.history.first?.captureID)
    let countBefore = board.changeCount
    panel.open(.history)
    try expect(
        try panel.route(stroke(100, repeating: true)) && panel.visible && board.changeCount == countBefore,
        "held F8 never pastes")
    try expect(try panel.route(stroke(100)), "F8 acts on the selected row")
    try drain(s)
    try expect(
        !panel.visible && board.string(forType: .string) == text && s.history.count == 1 && s.pendingRemoval == nil,
        "no external post in demo, keep the item")
    s.prefs.destinations = ["org.example.Test": PasteRule(name: "Test", style: .copy)]
    panel.open(.history)
    let unchanged = board.changeCount
    _ = try panel.route(stroke(100))
    try drain(s)
    try expect(panel.visible && board.changeCount == unchanged, "F8 respects destination copy-only policy")
    panel.hide()
    s.prefs.destinations = nil
    s.awaitRemoval(id, capture: attempt, pid: 0, plan: s.pastePlan(nil), receipt: nil)
    try expect(s.history.count == 1 && s.pendingRemoval == attempt && s.message != nil, "unconfirmed needs menu")
    s.resolveRemoval(id, capture: UUID(), verified: true)
    try drain(s)
    try expect(s.history.count == 1, "ignore a stale receipt")
    s.setPinned(true, captureID: attempt)
    try drain(s)
    s.resolveRemoval(id, capture: attempt, verified: true)
    try drain(s)
    try expect(s.history.first?.isPinned == true && !s.canUndoDeletion, "new pin prevents unattended deletion")
    s.setPinned(false, captureID: attempt)
    try drain(s)
    try withFixture(
        file, sql: "CREATE TRIGGER stopDelete BEFORE DELETE ON vault BEGIN SELECT RAISE(FAIL,'blocked'); END")
    s.resolveRemoval(id, capture: attempt, verified: true)
    try drain(s)
    try expect(s.history.first?.captureID == attempt && !s.canUndoDeletion, "storage failure keeps the original")
    try withFixture(file, sql: "DROP TRIGGER stopDelete")
    s.awaitRemoval(id, capture: attempt, pid: 0, plan: s.pastePlan(nil), receipt: nil)
    s.resolveRemoval(id, capture: attempt, verified: true)
    try drain(s)
    try expect(s.history.isEmpty && s.canUndoDeletion, "verified copy can be undone")
    try withFixture(
        file, sql: "CREATE TRIGGER stopUndo BEFORE INSERT ON vault BEGIN SELECT RAISE(FAIL,'blocked'); END")
    s.undoDeletion()
    try drain(s)
    try expect(s.history.isEmpty && s.canUndoDeletion, "failed undo keeps the same encrypted snapshot for a retry")
    try withFixture(file, sql: "DROP TRIGGER stopUndo")
    panel.open(.history)
    try expect(
        try panel.route(stroke(6, mods: .command, repeating: true)) && s.canUndoDeletion,
        "holding Command-Z does not consume undo")
    try expect(try panel.route(stroke(6, mods: .command)), "Command-Z works even in an empty history")
    try drain(s)
    panel.hide()
    try expect(s.history.first?.title == text && !s.canUndoDeletion, "undo restores the exact text")
    let restored = try unwrap(s.history.first)
    s.awaitRemoval(restored.id, capture: restored.captureID, pid: 0, plan: s.pastePlan(nil), receipt: nil)
    s.confirmRemoval()
    try drain(s)
    try expect(s.history.isEmpty && s.canUndoDeletion, "explicit confirmation still available")
}
