import AppKit
import CryptoKit

@MainActor
func checkHistoryBatches(_ directory: URL) throws {
    try checkPinnedHistory(directory)
    try checkJoinedText()
    try checkSequentialPaste()
    try checkBatchPanel()
    try checkBatchControls()
}

@MainActor
private func checkPinnedHistory(_ directory: URL) throws {
    let url = directory.appendingPathComponent("pinned.sqlite")
    let key = SymmetricKey(size: .bits256)
    let domain = "dev.wstrl.Clips.tests." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let library = try Library(Vault(url: url, key: key))
    var p = Preferences()
    p.maxItems = 3
    p.clearEvery = 300
    p.clearOnQuit = true
    defaults.set(try JSONEncoder().encode(p), forKey: "preferences.v1")
    let first = try unwrap(library.insert(Payload(text: "First"), prefs: p))
    let second = try unwrap(library.insert(Payload(text: "Second"), prefs: p))
    let third = try unwrap(library.insert(Payload(text: "Third"), prefs: p))
    let macro = Snippet(name: "Most recent", text: "{{history:1}}", macros: true)
    try library.saveFolders([Folder(name: "Folder", snippets: [macro])])
    let session = try Session(library: library, board: .withUniqueName(), defaults: defaults, demo: true)
    session.setPinned(true, captureID: first)
    try drain(session)
    try expect(session.history.map(\.id) == [third, second, first], "pinning never changes history ranks")
    try expect(
        session.rows(.history).map(\.pick) == [.history(first), .history(third), .history(second)], "pinned first")
    try expect(session.rows(.main, matching: "First").count == 1, "matching pin is not duplicated")
    session.select(.snippet(macro.id), pid: nil)
    try drain(session)
    try expect(session.board.string(forType: .string) == "Third", "template follows original history order")
    session.add(Payload(text: "Fourth"))
    try drain(session)
    try expect(session.history.map(\.title) == ["Fourth", "Third", "First"], "trim oldest unpinned item first")
    session.prefs.inlineCount = 1
    let menu = NSMenu()
    let menus = Menus(session)
    menus.populate(menu, .history)
    try expect(menu.items.compactMap { $0.representedObject as? Pick }.first == .history(first), "pin in native menu")
    try expect(menu.items.contains { $0.title == tr("menu.range", 3, 3) }, "groups count pins once")
    session.prefs.sort = .created
    session.add(Payload(text: "First"))
    try drain(session)
    let fresh = try unwrap(session.history.last)
    try expect(fresh.isPinned && fresh.id == first && fresh.captureID != first, "repeat inherits the pin only")
    session.setPinned(false, captureID: first)
    try drain(session)
    try expect(session.pinnedCount == 1, "stale command cannot unpin a replacement")
    session.delete(first)
    try drain(session)
    try expect(session.pinnedCount == 0 && session.canUndoDeletion, "individual deletion of a pin")
    session.undoDeletion()
    try drain(session)
    try expect(session.pinnedCount == 1, "undo restores pin metadata")
    session.setPinned(true, captureID: third)
    try drain(session)
    session.prefs.maxItems = 1
    try drain(session)
    try expect(session.prefs.maxItems == 2 && session.pinnedCount == 2, "limits cannot silently drop a pin")
    session.add(Payload(text: "No space"))
    try drain(session)
    try expect(session.message == Issue.pinnedLimit.errorDescription && session.history.count == 2, "explain full pins")
    session.setPinned(false, captureID: third)
    try drain(session)
    session.clear()
    try drain(session)
    try expect(session.history.map(\.id) == [first], "clear keeps pinned")
    session.add(Payload(text: "Ephemeral"))
    try drain(session)
    session.clear(scheduled: true)
    try drain(session)
    try expect(session.history.map(\.id) == [first], "scheduled clear keeps pinned")
    session.add(Payload(text: "On quit"))
    try session.finish()
    let restarted = try Library(Vault(url: url, key: key))
    try expect(restarted.records.count == 1 && restarted.records.first?.isPinned == true, "quit preserves only the pin")
    _ = try restarted.insert(Payload(text: "Overdue"), prefs: p)
    defaults.set(Date.distantPast, forKey: "clearDeadline")
    let next = try Session(library: restarted, board: .withUniqueName(), defaults: defaults, demo: true)
    try expect(next.history.map(\.id) == [first] && next.pinnedCount == 1, "launch cleanup preserves the pin")
    next.clear(includingPinned: true)
    try drain(next)
    try expect(next.history.isEmpty && next.folders.count == 1, "explicit clear all includes pins but keeps snippets")
    try next.finish()
    try expect(try Library(Vault(url: url, key: key)).records.isEmpty, "no deleted pin returns on launch")

    p.protect = false
    let hidden = try unwrap(restarted.insert(Payload(text: "protected", concealed: true), prefs: p))
    try mustFail("cannot pin confidential text") { try restarted.setPinned(true, captureID: hidden, prefs: p) }
    p.protect = true
    try restarted.apply(p)
    p.maxSize = 1
    let large = Payload([[Flavor(BoardType.pdf.rawValue, Data(repeating: 4, count: 620000))]])
    let id = try unwrap(restarted.insert(large, prefs: p))
    try restarted.setPinned(true, captureID: id, prefs: p)
    try mustFail("reserve bytes for pinned data") {
        _ = try restarted.insert(Payload(text: String(repeating: "B", count: 550000)), prefs: p)
    }
    try expect(try restarted.payload(id) == large && restarted.records.count == 1, "failed insert leaves pinned data")
    try restarted.deleteCopies([id])
    try expect(restarted.records.count == 1, "a delayed cleanup rechecks the pin at commit time")
}

@MainActor
private func checkJoinedText() throws {
    let library = try Library(Vault(key: SymmetricKey(size: .bits256)))
    var p = Preferences()
    let text = String(repeating: "Ж", count: 12000) + "👋"
    let a = try unwrap(library.insert(Payload(text: text), prefs: p))
    let payload = Payload([[Flavor(BoardType.rtf.rawValue, Data("{\\rtf1 Rich}".utf8))]], remote: true)
    let b = try unwrap(library.insert(payload, prefs: p))
    let mixed = Payload([
        [Flavor(BoardType.string.rawValue, Data("one".utf8))],
        [Flavor(BoardType.string.rawValue, Data("two".utf8))],
    ])
    let c = try unwrap(library.insert(mixed, prefs: p))
    let image = try unwrap(library.insert(Payload([[Flavor(BoardType.png.rawValue, Data([1]))]]), prefs: p))
    p.protect = false
    let hidden = try unwrap(library.insert(Payload(text: "private", concealed: true), prefs: p))
    let excluded = try unwrap(library.insert(Payload(mixed.items, source: "app.excluded", remote: true), prefs: p))
    p.excluded["app.excluded"] = "Example"
    for (separator, expected) in zip(JoinSeparator.allCases, ["\n", "\n\n", " ", ", ", "\t", ""]) {
        let value = try library.batchPayload([b, a, c], separator: separator, prefs: p)
        try expect(value.text == ["Rich", text, "one\ntwo"].joined(separator: expected), "uses full text and order")
        try expect(value.remote && value.items.count == 1 && !value.concealed, "remote marker preserved")
    }
    for invalid in [[a, hidden], [a, excluded], [a, UUID()], [b, image], [a, a], []] {
        try mustFail("no partial joins") { _ = try library.batchPayload(invalid, separator: .line, prefs: p) }
    }
    try expect(try library.batchPayload([b], separator: nil, prefs: p) == payload, "queue keeps rich representation")
    p.excludeRemote = true
    try mustFail("honor remote exclusion") { _ = try library.batchPayload([b], separator: nil, prefs: p) }
    p.itemSize = 1
    let big = try unwrap(library.insert(Payload(text: String(repeating: "x", count: mebibyte - 1)), prefs: p))
    let preview = try unwrap(library.batchPayload([big], separator: .line, prefs: p, preview: true).text)
    try expect(
        preview.hasPrefix(String(repeating: "x", count: 16000) + "\n…") && preview.count < 16100,
        "large preview is explicitly abbreviated")
    try expect(
        try library.batchPayload([big], separator: .line, prefs: p).byteCount == mebibyte - 1,
        "preview never abbreviates a subsequent paste")
    try mustFail("check size including separator") {
        _ = try library.batchPayload([big, c], separator: .line, prefs: p)
    }
}

@MainActor
private func checkSequentialPaste() throws {
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let p = Preferences()
    let a = try unwrap(lib.insert(Payload(text: "A"), prefs: p))
    let b = try unwrap(lib.insert(Payload(text: "B"), prefs: p))
    let c = try unwrap(lib.insert(Payload(text: "C"), prefs: p))
    let pdf = Flavor(BoardType.pdf.rawValue, Data([1, 2, 3]))
    let file = try unwrap(lib.insert(Payload([[pdf]]), prefs: p))
    let gone = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")
    let url = Flavor(BoardType.fileURL.rawValue, gone.dataRepresentation)
    let broken = try unwrap(lib.insert(Payload([[url]]), prefs: p))
    let board = NSPasteboard.withUniqueName()
    var writer = BoardMonitor(board)
    let state = try Session(library: lib, board: board, defaults: nil, demo: true)
    defer { try? state.finish() }
    state.prefs.automatic = false
    try expect(state.prefs.shortcuts["nextPaste"] == nil, "no global shortcut is taken by default")
    try mustFail("queue cannot intercept the system paste command") {
        try state.setShortcut(
            "nextPaste", chord: KeyChord(code: UInt32(PasteTarget.pasteKeyCode()), flags: KeyChord.cmd))
    }
    try mustFail("queue shortcut respects other actions") {
        try state.setShortcut("nextPaste", chord: KeyChord.standard["main"])
    }
    let original = state.history
    let baseline = board.changeCount
    state.startQueue([c, b, c], pid: 101)
    try expect(state.pasteQueue == nil && board.changeCount == baseline, "reject duplicate queue entry")
    state.startQueue([b, file, a], pid: 101)
    state.nextPaste(pid: 101)
    try drain(state)
    try expect(
        board.string(forType: .string) == "B" && state.pasteQueue?.progress == "1/3"
            && state.pasteQueue?.prepared == true, "one write per step")
    state.poll(force: true)
    try drain(state)
    try expect(state.history == original, "manual paste does not re-record a queued copy")
    let count = board.changeCount
    state.nextPaste(pid: 102)
    try drain(state)
    try expect(state.message == Issue.queueTarget.errorDescription && board.changeCount == count, "app change blocks")
    try expect(state.pasteQueue?.remaining.first == file, "no entry is consumed when target changes")
    state.nextPaste(pid: 102, confirmSwitch: true)
    try drain(state)
    try expect(board.data(forType: .pdf) == pdf.bytes && state.pasteQueue?.destination == 102, "confirm new app")
    state.nextPaste(pid: 102)
    try drain(state)
    try expect(state.pasteQueue?.atEnd == true && board.string(forType: .string) == "A", "last step remains available")
    state.nextPaste(pid: 102)
    try expect(state.pasteQueue == nil, "explicit finish")
    try expect(state.history == original, "originals and their order remain unchanged")

    state.startQueue([broken, b], pid: nil)
    try drain(state)
    try expect(
        state.pasteQueue?.remaining.first == broken && board.string(forType: .string) == "A",
        "failed file read never advances")
    state.cancelQueue()
    try expect(state.pasteQueue == nil && state.history == original, "cancel after file read failure")
    state.startQueue([c, a, b], pid: nil)
    state.cancelQueue()
    try drain(state)
    try expect(state.pasteQueue == nil && board.string(forType: .string) == "A", "cancel before async callback")
    state.startQueue([b, a], pid: nil)
    try writer.write(Payload(text: "outside"), to: board)
    try drain(state)
    try expect(
        state.pasteQueue?.remaining.first == b && board.string(forType: .string) == "outside",
        "clipboard race does not advance or overwrite")
    state.nextPaste(pid: nil)
    try drain(state)
    try expect(state.pasteQueue?.remaining.first == a && board.string(forType: .string) == "B", "explicit retry")
    state.add(Payload(text: "A"))
    try drain(state)
    try expect(state.pasteQueue == nil, "repeated copy invalidates the queued capture despite stable record ID")
    state.startQueue([c, b], pid: nil)
    try drain(state)
    state.delete(b)
    try drain(state)
    try expect(state.pasteQueue == nil, "deleting an upcoming entry cancels queue")
    state.undoDeletion()
    try drain(state)
    try expect(state.history.count == original.count && state.pasteQueue == nil, "undo never resurrects queue")
    let last = board.changeCount
    state.startQueue([b, c], pid: nil)
    state.suspend(Notification(name: NSWorkspace.screensDidSleepNotification))
    try drain(state)
    try expect(state.pasteQueue == nil && board.changeCount == last, "sleep cancels pending paste")
    state.resume(Notification(name: NSWorkspace.screensDidWakeNotification))
    state.startQueue([b, c], pid: nil)
    state.prefs.excludeRemote.toggle()
    try drain(state)
    try expect(state.pasteQueue == nil && board.changeCount == last, "privacy changes cancel in-flight queue")
    state.join([b, c], separator: .tab, pid: nil, copyOnly: true)
    try writer.write(Payload(text: "raced join"), to: board)
    try drain(state)
    try expect(board.string(forType: .string) == "raced join", "join respects pasteboard ownership")
    state.join([b, file], separator: .line, pid: nil, copyOnly: true)
    try drain(state)
    try expect(
        board.string(forType: .string) == "raced join" && state.message == Issue.noText.errorDescription,
        "invalid join leaves board untouched")
    state.startQueue([c, b], pid: nil)
    state.clear()
    try drain(state)
    try expect(
        state.pasteQueue == nil && state.history.isEmpty && board.string(forType: .string) == "raced join",
        "clear cancels pending queue and preserves clipboard")
}

@MainActor
private func checkBatchPanel() throws {
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    var p = Preferences()
    p.protect = false
    let protected = try unwrap(lib.insert(Payload(text: "secret", concealed: true), prefs: p))
    let a = try unwrap(lib.insert(Payload(text: "Alpha"), prefs: p))
    let b = try unwrap(lib.insert(Payload(text: "Beta"), prefs: p))
    let c = try unwrap(lib.insert(Payload(text: "Gamma"), prefs: p))
    let d = try unwrap(lib.insert(Payload(text: "Delta"), prefs: p))
    try lib.saveFolders([Folder(name: "Examples", snippets: [Snippet(name: "Welcome", text: "Hello")])])
    let domain = "dev.wstrl.Clips.tests." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    defaults.set(try JSONEncoder().encode(p), forKey: "preferences.v1")
    let session = try Session(library: lib, board: .withUniqueName(), defaults: defaults, demo: true)
    let panel = SearchPanel(session)
    defer {
        panel.hide()
        try? session.finish()
    }
    let board = session.board
    let original = board.changeCount
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], held: Bool = false) throws {
        let event = try unwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: held, keyCode: code))
        try expect(panel.route(event), "panel handles \(code)")
    }
    session.startQueue([protected, d], pid: nil)
    try expect(session.pasteQueue == nil && session.message == Issue.privacy.errorDescription, "no concealed queue")
    session.message = nil
    panel.open(.main)
    try key(125)
    try key(35, .command)
    try key(35, .command, held: true)
    try drain(session)
    try expect(
        panel.selectedItem == .history(c) && panel.selection == 0 && session.pinnedCount == 1, "pin follows focus")
    try key(37, .command)
    try expect(panel.selecting && panel.count == 4, "multiple selection limits results to eligible history")
    try key(49)
    try key(49, held: true)
    try key(125)
    try key(125)
    try key(49)
    try expect(panel.marked == [c, b], "space marks nonadjacent rows in user order")
    panel.searchFor("Alpha")
    try key(49, .shift)
    try expect(panel.marked == [c, b, a], "selection survives filtering")
    try key(126, .command)
    try expect(panel.marked == [c, a, b], "move selected row earlier")
    try key(15, .command)
    try expect(panel.marked == [b, a, c], "reverse ordered selection")
    try key(53)
    try key(51, .command)
    try expect(session.history.count == 5 && panel.selecting && panel.marked.count == 3, "no accidental bulk delete")
    try key(34, .command)
    try drain(session)
    try expect(panel.previewing && board.changeCount == original, "preview never writes to the clipboard")
    try key(53)
    try expect(panel.selecting && !panel.previewing, "escape closes preview first")
    try key(8, .command)
    try drain(session)
    try expect(!panel.visible && board.string(forType: .string) == "Beta\nAlpha\nGamma", "join from keyboard")
    panel.open(.main, selecting: true)
    try expect(panel.marked.isEmpty && panel.selecting, "selection mode from native menu")
    try key(49)
    try key(125)
    try key(49)
    try key(36, .option)
    try drain(session)
    try expect(!panel.visible && session.pasteQueue?.remaining.first == d, "start keyboard queue")
    let menu = NSMenu()
    let menus = Menus(session)
    menus.populate(menu, .main)
    try expect(
        menu.items.contains { $0.representedObject as? String == "nextPaste" }
            && menu.items.contains { $0.representedObject as? String == "cancelQueue" },
        "queue controls in standard menu")
    panel.open(.main)
    try key(45, .command, held: true)
    try expect(session.pasteQueue != nil && panel.visible, "held next key cannot skip items")
    try key(45, .command)
    try drain(session)
    try expect(session.pasteQueue?.atEnd == true && board.string(forType: .string) == "Delta", "queue step from panel")
    session.cancelQueue()
    panel.open(.history, selecting: true)
    try key(49)
    try key(53)
    try expect(!panel.selecting && panel.marked.isEmpty && panel.visible, "escape clears selection without closing")
    try key(53)
    try expect(!panel.visible, "second escape closes")
    // Keep an in-progress merge cancellable, including when a large payload is still being read.
    panel.open(.history, selecting: true)
    try key(49)
    try key(125)
    try key(49)
    let before = board.changeCount
    try key(36)
    panel.hide()
    try drain(session)
    try expect(board.changeCount == before, "closing before a merge is prepared cancels delivery")
    panel.open(.history, selecting: true)
    try key(49)
    try key(125)
    try key(49)
    try key(36)
    var writer = BoardMonitor(board)
    try writer.write(Payload(text: "Edited elsewhere"), to: board)
    try drain(session)
    try expect(panel.selecting && panel.marked.count == 2 && panel.visible, "board conflict keeps marks for retry")
    try expect(board.string(forType: .string) == "Edited elsewhere", "conflict preserves newer clipboard")
    try key(36)
    try drain(session)
    try expect(
        board.string(forType: .string) == "Gamma\nDelta" && !panel.visible, "manual retry completes the selection")
}

@MainActor
private func checkBatchControls() throws {
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let p = Preferences()
    let a = try unwrap(lib.insert(Payload(text: "Line one"), prefs: p))
    let b = try unwrap(lib.insert(Payload(text: "Line two"), prefs: p))
    let file = Payload([[Flavor(BoardType.pdf.rawValue, Data([3, 5, 7]))]])
    let pdf = try unwrap(lib.insert(file, prefs: p))
    let board = NSPasteboard.withUniqueName()
    let session = try Session(library: lib, board: board, defaults: nil, demo: true)
    session.prefs.automatic = false
    let panel = SearchPanel(session)
    defer {
        panel.hide()
        try? session.finish()
    }
    panel.open(.history)
    try drain(session)
    let view = try unwrap(panel.window.contentView)
    func nested(_ root: NSView) -> [NSView] { root.subviews + root.subviews.flatMap(nested) }
    let table = try unwrap(nested(view).compactMap { $0 as? NSTableView }.first)
    func context(_ row: Int, action: String) throws {
        view.layoutSubtreeIfNeeded()
        let frame = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        let mouse = try unwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try unwrap(table.menu(for: mouse))
        let index = try unwrap(menu.items.firstIndex { $0.representedObject as? String == action })
        menu.performActionForItem(at: index)
        try drain(session)
    }
    try context(2, action: "pin")
    try expect(
        session.history.first(where: \.isPinned)?.id == a && panel.selectedItem == .history(a),
        "right-click pins exactly the chosen row")
    try context(0, action: "mark")
    try context(2, action: "mark")
    try expect(panel.marked == [a, b], "context menu starts a selection and adds another item")
    try context(2, action: "earlier")
    try expect(panel.marked == [b, a], "mouse reorders even with pinned entries")
    let separator = try unwrap(nested(view).compactMap { $0 as? NSPopUpButton }.first)
    separator.selectItem(at: JoinSeparator.comma.rawValue)
    try expect(separator.sendAction(separator.action, to: separator.target), "separator dispatch")
    func button(_ label: String) throws -> NSButton {
        try unwrap(
            nested(view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label || $0.title == label })
    }
    try button(tr("selection.preview")).performClick(nil)
    try drain(session)
    let preview = try unwrap(nested(view).compactMap { $0 as? NSTextView }.first { !$0.isEditable })
    try expect(panel.previewing && preview.string == "Line two, Line one", "preview includes chosen delimiter")
    try button(panel.actionTitle).performClick(nil)
    try drain(session)
    try expect(board.string(forType: .string) == "Line two, Line one" && !panel.visible, "mouse join matches preview")
    panel.open(.history)
    try button(tr("selection.start")).performClick(nil)
    try context(1, action: "mark")
    try context(0, action: "mark")
    try expect(panel.marked == [pdf, a], "mixed selections permitted")
    let mergeButton = try button(panel.actionTitle)
    try expect(!mergeButton.isEnabled, "plain-text join unavailable for mixed selection")
    let queued = try button(tr("one.by.one"))
    try expect(queued.isEnabled, "mixed items can still be queued")
    queued.performClick(nil)
    try drain(session)
    try expect(
        board.data(forType: .pdf) == Data([3, 5, 7]) && session.pasteQueue?.remaining.first == a,
        "queue preserves PDF and order")
    panel.open(.history)
    try button(tr("cancel.queue")).performClick(nil)
    try drain(session)
    try expect(panel.visible && session.pasteQueue == nil && session.history.count == 3, "cancel from the panel")
}
