import AppKit
import CryptoKit

@MainActor
func drain(_ session: Session) throws {
    // Completions can enqueue a second write (touch, OCR or remembering a snippet).
    for _ in 0..<3 {
        try session.store.finish { _ in }
        var done = false
        DispatchQueue.main.async { done = true }
        let deadline = Date().addingTimeInterval(2)
        while !done && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        guard done else { throw Failure.expected("main queue stalled") }
    }
}

@MainActor
private func checkPastePermissions(_ session: Session) throws {
    let privacy = "x-apple.systempreferences:com.apple.preference.security"
    let pane = privacy + "?Privacy_Accessibility"
    var opened = [String]()
    session.needsAccessibility = true
    try expect(session.showsPasteSettings, "show the permission button when access is missing")
    session.accessibilitySettings { url in
        opened.append(url.absoluteString)
        return true
    }
    try expect(opened == [pane] && session.message == nil, "open the paste permission pane directly")
    try expect(session.needsAccessibility, "opening settings does not imply consent")
    for fallback in [true, false] {
        opened.removeAll()
        session.accessibilitySettings { url in
            opened.append(url.absoluteString)
            return fallback && url.absoluteString == privacy
        }
        try expect(opened == [pane, privacy], "fall back to Privacy & Security")
        try expect(session.message?.isEmpty == false, "show a manual route if the pane cannot be opened")
        session.message = nil
    }
    session.prefs.automatic = false
    try expect(!session.showsPasteSettings, "manual paste needs no permission prompt")
    session.prefs.automatic = true
    session.needsAccessibility = false
    try expect(!PasteTarget.canPaste(to: nil) && !PasteTarget.canPaste(to: 0), "no valid paste target")
    try expect(PasteTarget.canPaste(to: getpid()), "local editor needs no access to other apps")
    if #available(macOS 27.3, *) {
        try expect(session.showsPasteSettings, "keep app selection available with partial access")
        let key = kAXTrustedCheckOptionTargetBundleIdentifier as String
        func approved(_ options: CFDictionary?) -> Bool {
            guard let options = options as? [String: String], options.count == 1 else { return false }
            return options[key] == "test.editor"
        }
        try expect(PasteTarget.allowsPaste(in: "test.editor", check: approved), "check the selected app silently")
        try expect(!PasteTarget.allowsPaste(in: "test.mail", check: approved), "another app is not covered")
        try expect(!PasteTarget.allowsPaste(in: nil, check: approved), "an unknown app cannot use partial access")
        try expect(
            PasteTarget.allowsPaste(in: nil) { options in
                (options as? [String: String]) == [key: kAXTrustedCheckTargetAllApplications as String]
            }, "an unidentified target requires existing access to all apps")
    } else {
        try expect(!session.showsPasteSettings, "hide the prompt when legacy access is granted")
        try expect(PasteTarget.allowsPaste(in: "test.editor") { $0 == nil }, "legacy check does not prompt")
    }
}

@MainActor
func checkIntegration(_ directory: URL) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let board = NSPasteboard.withUniqueName()
    let name = "dev.wstrl.Clips.tests." + UUID().uuidString
    let prefs = try unwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    var writer = BoardMonitor(board)
    func publish(_ value: String) throws { try writer.write(Payload(text: value), to: board) }
    let file = directory.appendingPathComponent("integration.sqlite")
    let key = SymmetricKey(size: .bits256)
    let vault = try Vault(url: file, key: key)
    let library = try Library(vault)
    try publish("before launch")
    let session = try Session(library: library, board: board, defaults: prefs, demo: true)
    try checkPastePermissions(session)
    session.prefs.ocr = false
    session.prefs.maxItems = 0
    try expect(session.prefs.maxItems == 1, "normalize through published prefs")
    session.prefs.maxItems = 120
    session.poll(force: true)
    try drain(session)
    try expect(session.history.isEmpty, "start doesn't import the current pasteboard")
    let start = Date()
    for i in 0..<100 {
        try publish("copy \(i)")
        session.poll()
    }
    try drain(session)
    let elapsed = Date().timeIntervalSince(start)
    try expect(session.history.map(\.title) == (0..<100).reversed().map { "copy \($0)" }, "ordered serial writes")
    print("100 private pasteboard writes with a sample after each, SQLite and AES-GCM in \(Int(elapsed * 1000)) ms")
    try publish("superseded")
    try publish("latest")
    session.poll()
    try drain(session)
    try expect(
        session.history.first?.label == "latest" && session.history.count == 101, "multiple writes between polls")
    let before = board.changeCount
    let newest = try unwrap(session.history.first?.id)
    try session.prefs.setModifier(.option, for: .remove)
    try session.prefs.setModifier(.control, for: .pasteRemove)
    session.select(.history(newest), keys: [.command, .option], pid: nil)
    try drain(session)
    try expect(board.changeCount == before && session.history.count == 101, "ambiguous key never touches clipboard")
    session.select(.history(newest), keys: [.option], pid: nil)
    try drain(session)
    try expect(session.history.count == 100 && board.changeCount == before, "delete does not paste")
    let restored = try unwrap(session.history.last)
    session.select(.history(restored.id), keys: [.control], pid: nil)
    try drain(session)
    try expect(board.string(forType: .string) == restored.title, "without accessibility selection copies")
    try expect(session.history.contains(where: { $0.id == restored.id }), "no delivery means no deletion")
    session.poll()
    try drain(session)
    try expect(session.history.count == 100, "selected item is not recaptured")
    session.select(.history(restored.id), pid: nil)
    try publish("copy wins over late paste")
    try drain(session)
    try expect(board.string(forType: .string) == "copy wins over late paste", "newer pasteboard wins")
    session.poll()
    try drain(session)
    session.pause(seconds: nil)
    try publish("during pause")
    session.poll()
    session.togglePause()
    session.poll()
    try drain(session)
    try expect(!session.history.contains(where: { $0.title == "during pause" }), "resume baselines without reading")
    session.suspend(Notification(name: NSWorkspace.sessionDidResignActiveNotification))
    session.suspend(Notification(name: NSWorkspace.screensDidSleepNotification))
    session.resume(Notification(name: NSWorkspace.screensDidWakeNotification))
    try expect(session.blocked, "screen wake cannot resume inactive session")
    try publish("asleep")
    session.resume(Notification(name: NSWorkspace.sessionDidBecomeActiveNotification))
    session.poll()
    try drain(session)
    try expect(!session.blocked && session.history.first?.label != "asleep", "resumed safely")
    session.prefs.screenshots = true
    session.prefs.enabled.remove(.image)
    try expect(!session.prefs.screenshots, "disabling pictures disables screenshot capture")
    session.prefs.enabled.insert(.image)
    let pdf = Payload([[Flavor(BoardType.pdf.rawValue, Data("%PDF-demo".utf8))]])
    session.add(pdf)
    try drain(session)
    let pdfID = try unwrap(session.history.first?.id)
    let oldCount = board.changeCount
    session.select(.history(pdfID), keys: [.command], pid: nil)
    try drain(session)
    try expect(
        board.changeCount == oldCount && session.history.first?.id == pdfID, "plain PDF keeps clipboard and history")
    try mustFail("duplicate shortcuts") { try session.setShortcut("pause", chord: KeyChord.standard["main"]) }
    try mustFail("settings remains accessible") { try session.setShortcut("settings", chord: nil) }
    let editor = EditorState(session)
    editor.appendSnippet()
    let initial = try unwrap(editor.itemID)
    let firstFolder = try unwrap(editor.folderID)
    editor.changeItem(initial, delay: true) { item in
        item.name = "Ответ"
        item.text = "Добрый день, {{clipboard|trim}}!"
        item.macros = true
    }
    try publish("  Олег ")
    session.prefs.rememberSnippets = true
    session.select(.snippet(initial), pid: nil)
    try drain(session)
    try expect(board.string(forType: .string) == "Добрый день, Олег!", "clipboard macro")
    try expect(!session.history.contains(where: { $0.title.contains("Олег") }), "derived snippets kept out of history")
    try writer.write(Payload(text: "protected", concealed: true), to: board)
    let secretCount = board.changeCount
    session.select(.snippet(initial), pid: nil)
    try drain(session)
    try expect(board.changeCount == secretCount, "blocked clipboard substitutions leave pasteboard alone")
    editor.duplicate(initial)
    let copy = try unwrap(editor.itemID)
    try expect(copy != initial, "snippet copy has separate identity")
    editor.changeItem(copy) {
        $0.macros = false
        $0.text = "Welcome"
    }
    editor.appendFolder()
    let secondFolder = try unwrap(editor.folderID)
    editor.move(copy, to: secondFolder)
    try expect(editor.item?.id == copy && editor.folder?.snippets.count == 1, "move between folders")
    try expect(
        session.rows(.folder(firstFolder), matching: "ответ добрый").count == 1, "case-insensitive multiword match")
    editor.changeFolder(secondFolder) { $0.enabled = false }
    try expect(session.rows(.snippets).count == 1 && session.snippet(copy) == nil, "inactive folder")
    editor.changeFolder(secondFolder) { $0.enabled = true }
    session.select(.snippet(copy), pid: nil)
    try drain(session)
    try expect(session.history.first?.title == "Welcome", "remember literal snippet")
    editor.changeItem(copy) {
        $0.text = "{{history:1|uppercase}}"
        $0.macros = true
    }
    session.select(.snippet(copy), pid: nil)
    try drain(session)
    try expect(board.string(forType: .string) == "WELCOME", "history substitution")
    session.prefs.inlineCount = 3
    session.prefs.folderSize = 10
    session.prefs.numericShortcuts = true
    let menu = NSMenu()
    let menus = Menus(session)
    menus.populate(menu, .history)
    let top = menu.items.filter { $0.representedObject is Pick }
    try expect(top.count == 3 && top.map(\.keyEquivalent) == ["1", "2", "3"], "numbered inline history")
    try expect(
        menu.items.contains(where: {
            $0.title == localized("С 4 по 13", "From 4 to 13") && $0.submenu?.numberOfItems == 10
        }),
        "menu page boundaries")
    session.prefs.startZero = true
    menus.populate(menu, .folder(firstFolder))
    try expect(menu.items.last?.keyEquivalent == "0", "folder shortcuts start at zero")
    session.prefs.protect = false
    session.add(Payload(text: "confidential data", concealed: true))
    try drain(session)
    let hidden = try unwrap(session.rows(.history).first)
    try expect(
        hidden.clip?.hidden == true && hidden.tip == nil && !hidden.title.contains("data"), "hidden label and tooltip")
    try expect(session.rows(.main, matching: "confidential data").isEmpty, "protected text is not searchable")
    session.prefs.protect = true
    try drain(session)
    try expect(!session.history.contains(where: \.hidden), "restored protection")
    let id = try unwrap(session.history.last?.id)
    let count = board.changeCount
    session.select(.history(id), pid: nil)
    session.clear()
    try drain(session)
    try expect(board.changeCount == count && session.history.isEmpty, "clear cancels pending paste")
    try publish("after clear")
    session.poll()
    try drain(session)
    try expect(session.history.count == 1, "post-clear copy")
    session.prefs.clearOnQuit = true
    editor.changeItem(copy, delay: true) { $0.text = "Saved on quit" }
    let savedFolders = session.folders
    let onExit = try unwrap(board.string(forType: .string))
    try session.finish()
    let nextBoard = NSPasteboard.withUniqueName()
    try writer.write(Payload(text: onExit), to: nextBoard)
    let reopened = try Library(Vault(url: file, key: key))
    let next = try Session(library: reopened, board: nextBoard, defaults: prefs, demo: true)
    next.poll()
    try drain(next)
    try expect(next.history.isEmpty, "no resurrection after exit")
    try expect(next.folders == savedFolders && next.prefs.maxItems == 120, "flush deferred edits and settings on quit")
    try next.finish()
}

@MainActor
func checkSearchDeletion() throws {
    let board = NSPasteboard.withUniqueName()
    let library = try Library(Vault(key: SymmetricKey(size: .bits256)))
    for text in ["first", "second", "third", "fourth"] {
        try library.insert(Payload(text: text), prefs: Preferences())
    }
    let session = try Session(library: library, board: board, defaults: nil, demo: true)
    defer { try? session.finish() }
    let panel = SearchPanel(session)
    let initial = session.history.map(\.id)
    let count = board.changeCount
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags, repeating: Bool = false) throws -> Bool {
        let event = try unwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: repeating, keyCode: code))
        let handled = panel.route(event)
        try drain(session)
        return handled
    }

    panel.searchFor("four")
    try expect(try !press(51, .command), "editing a query leaves deletion to the field")
    panel.searchFor("")
    try expect(panel.selection == 0, "empty query has a selected record")
    _ = try press(51, .command, repeating: true)
    _ = try press(117, [])
    _ = try press(117, [.option, .command])
    try expect(session.history.map(\.id) == initial, "editing and extra modifiers cannot delete records")
    try expect(try press(51, .command), "explicit history deletion")
    panel.searchFor("")
    _ = try press(51, .command, repeating: true)
    _ = try press(117, .command, repeating: true)
    try expect(session.history.map(\.id) == Array(initial.dropFirst()), "holding delete removes just one record")
    try session.prefs.setModifier(.option, for: .remove)
    try expect(try press(36, .option), "delete with a configured modifier")
    panel.searchFor("")
    _ = try press(36, .option, repeating: true)
    _ = try press(76, .option, repeating: true)
    try expect(session.history.map(\.id) == Array(initial.dropFirst(2)), "holding return removes just one record")
    try expect(board.changeCount == count, "deleting in search never changes the clipboard")
}

@MainActor
func checkTimers() throws {
    let board = NSPasteboard.withUniqueName()
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let state = try Session(library: Library(vault), board: board, defaults: nil, demo: true)
    state.prefs.ocr = false
    var writer = BoardMonitor(board)
    state.startTimers()
    try expect(state.pollerActive, "watcher starts when capture is allowed")
    var slowest = TimeInterval(0)
    for i in 1...12 {
        let start = Date()
        let marker = "Timed copy \(i)"
        try writer.write(Payload(text: marker), to: board)
        while state.history.first?.title != marker && Date().timeIntervalSince(start) < 1 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        let latency = Date().timeIntervalSince(start)
        slowest = max(latency, slowest)
        try expect(state.history.first?.title == marker, "polling timer picked up copy \(i)")
    }
    try expect(state.history.count == 12, "distinct changes kept by real timer")
    print("Timer saw 12 of 12 sequential copies, longest observed delay \(Int(slowest * 1000)) ms")
    state.pause(seconds: 0.12)
    try expect(!state.pollerActive, "a timed pause stops the fast polling timer")
    state.startTimers()
    try expect(!state.pollerActive, "starting timers twice cannot bypass a pause")
    try writer.write(Payload(text: "skip this"), to: board)
    RunLoop.main.run(until: Date().addingTimeInterval(0.38))
    try expect(
        state.prefs.pausedUntil == nil && state.history.count == 12 && state.pollerActive,
        "temporary pause expires without recording paused content")
    try writer.write(Payload(text: "resumed"), to: board)
    RunLoop.main.run(until: Date().addingTimeInterval(0.30))
    try expect(state.history.first?.title == "resumed", "timed resume enables next copy")
    state.suspend(Notification(name: NSWorkspace.screensDidSleepNotification))
    state.suspend(Notification(name: NSWorkspace.sessionDidResignActiveNotification))
    try writer.write(Payload(text: "asleep"), to: board)
    state.resume(Notification(name: NSWorkspace.screensDidWakeNotification))
    try expect(!state.pollerActive, "screen wake alone cannot override session lock")
    state.resume(Notification(name: NSWorkspace.sessionDidBecomeActiveNotification))
    try expect(state.pollerActive && state.monitor.count == board.changeCount, "wake resets board before polling")
    state.togglePause()
    try writer.write(Payload(text: "manual pause"), to: board)
    try expect(!state.pollerActive, "indefinite pause stops polling")
    state.togglePause()
    state.poll(force: true)
    try drain(state)
    try expect(state.pollerActive && state.history.count == 13, "no paused or locked copies on manual resume")
    try state.finish()
    try expect(!state.pollerActive, "finish invalidates polling")
    let name = "dev.wstrl.Clips.tests." + UUID().uuidString
    let prefs = try unwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    var settings = Preferences()
    settings.clearEvery = 300
    prefs.set(try JSONEncoder().encode(settings), forKey: "preferences.v1")
    prefs.set(Date().addingTimeInterval(-30), forKey: "clearDeadline")
    let next = try Session(library: Library(vault), board: .withUniqueName(), defaults: prefs, demo: true)
    try expect(next.history.isEmpty, "overdue scheduled clear happens at launch")
    try expect((prefs.object(forKey: "clearDeadline") as? Date ?? Date.distantPast) > Date(), "next clear scheduled")
    try next.finish()
}

@MainActor
func checkAdditionalFormats(_ directory: URL) throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var reader = BoardMonitor(board)
    var writer = BoardMonitor(board)
    var prefs = Preferences()
    func sample() throws -> Payload? { try reader.sample(board, active: nil, prefs: prefs) }
    try expect(PasteTarget.pasteKeyCode() < 128, "resolve the paste key for the current layout")
    try expect(
        !PasteTarget.send(pid: 0, cursor: nil, length: 0, board: board, expected: board.changeCount - 1),
        "late paste refused before creating events")
    let first = directory.appendingPathComponent("Макет 1.pdf")
    let second = directory.appendingPathComponent("Proof 2.rtf")
    let files = Payload([first, second].map { [Flavor(BoardType.fileURL.rawValue, $0.dataRepresentation)] })
    try writer.write(files, to: board)
    let result = try unwrap(sample())
    try expect(result.fileURLs == [first, second] && result.kind == .files, "multiple file references")
    try writer.write(result, to: board)
    try expect(try sample()?.fileURLs == [first, second], "multiple file round trip")
    board.declareTypes([.legacyFiles], owner: nil)
    try expect(board.setPropertyList([first.path, second.path], forType: .legacyFiles), "legacy filename list written")
    try expect(try sample()?.fileURLs == [first, second], "legacy file conversion")
    let rich = Flavor(BoardType.rtf.rawValue, Data("{\\rtf1\\ansi Example}".utf8))
    let markup = Flavor(BoardType.html.rawValue, Data("<b>Example</b>".utf8))
    let plain = Flavor(BoardType.string.rawValue, Data("Example".utf8))
    try writer.write(Payload([[rich, plain, markup]]), to: board)
    let mixed = try unwrap(sample())
    try expect(
        mixed.items.first?.contains(markup) == true && mixed.items.first?.contains(rich) == true, "HTML and RTF survive"
    )
    try expect(try mixed.plain().items == [[plain]], "plain mode strips formatting")
    try expect(try Payload([[rich]]).plain().text == "Example", "RTF-only plain conversion")
    prefs.enabled.remove(.html)
    try writer.write(Payload([[rich, plain, markup]]), to: board)
    try expect(try sample()?.items.first?.contains(markup) == false, "disabled HTML ignored")
    let tiff = Flavor(BoardType.tiff.rawValue, Data([1, 2]))
    let png = Flavor(BoardType.png.rawValue, Data([3, 4]))
    try writer.write(Payload([[tiff, png]]), to: board)
    try expect(try sample()?.items == [[png]], "PNG preferred without TIFF duplication")
    let group = NSPasteboardItem()
    group.setString("sensitive", forType: .string)
    let other = NSPasteboardItem()
    other.setString("second", forType: .string)
    other.setData(Data(), forType: .secret)
    board.clearContents()
    board.writeObjects([group, other])
    try expect(try sample() == nil, "confidential marker on second item covers all")
    var remote = files
    remote.remote = true
    try writer.write(remote, to: board)
    try expect(try sample() == nil, "no remote file dereference")
    let transient = NSPasteboardItem()
    transient.setString("auto", forType: .string)
    transient.setData(Data(), forType: .generated)
    board.clearContents()
    board.writeObjects([transient])
    try expect(try sample() == nil, "auto-generated marker")
    try mustFail("plain paste cannot lose one of several objects") { _ = try Payload([[plain], [png]]).plain() }
    try expect("Строка".shortened(3) == "Стр", "no decorative truncation glyphs")
    let original = "Документ 2.0 — https://example.org/a-b…\n• 1 · 2 – 3."
    try writer.write(Payload(text: original), to: board)
    let preserved = try unwrap(sample())
    try expect(preserved.summary == original, "preserve user punctuation in the history")
    try writer.write(preserved.plain(), to: board)
    try expect(board.string(forType: .string) == original, "plain paste preserves user punctuation")
    let templates = [Folder(name: "Тексты", snippets: [Snippet(name: "Текст", text: original)])]
    let roundTrip = try SnippetXML.decode(SnippetXML.encode(templates))
    try expect(roundTrip.first?.snippets.first?.text == original, "XML preserves user punctuation")
}
