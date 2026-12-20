import AppKit
import CryptoKit

@MainActor
func checkAudit(_ directory: URL) throws {
    let name = "dev.wstrl.Clips.tests." + UUID().uuidString
    let prefs = try unwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let key = SymmetricKey(size: .bits256)
    let file = directory.appendingPathComponent("regressions.sqlite")
    let vault = try Vault(url: file, key: key)
    let lib = try Library(vault)
    var settings = Preferences()
    settings.clearEvery = 3600
    settings.ocr = false
    settings.automatic = false
    let old = try unwrap(lib.insert(Payload(text: "A"), prefs: settings))
    let entry = Snippet(name: "expand", text: "{{history:1..2}}", macros: true)
    try lib.saveFolders([Folder(name: "Snippets", snippets: [entry])])
    prefs.set(try JSONEncoder().encode(settings), forKey: "preferences.v1")
    prefs.set(Date().addingTimeInterval(0.25), forKey: "clearDeadline")
    let board = NSPasteboard.withUniqueName()
    var writer = BoardMonitor(board)
    let session = try Session(library: lib, board: board, defaults: prefs, demo: true)
    try writer.write(Payload(text: "B"), to: board)
    session.prefs.enabled.remove(.pdf)
    session.poll()
    session.select(.snippet(entry.id), pid: nil)
    try drain(session)
    try expect(board.string(forType: .string) == "B\nA", "queued history expansion and unrelated format change")
    let gate = DispatchSemaphore(value: 0)
    session.store.perform({ _ in _ = gate.wait(timeout: .now() + 2) }, completion: { _ in })
    session.select(.history(old), pid: nil)
    session.select(.snippet(entry.id), pid: nil)
    try expect(session.message == Issue.busy.errorDescription, "second selection explains the ongoing action")
    gate.signal()
    try drain(session)
    try expect(session.message == nil, "successful copy clears temporary errors")
    let pause = DispatchSemaphore(value: 0)
    session.store.perform({ _ in _ = pause.wait(timeout: .now() + 2) }, completion: { _ in })
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    session.maintain()
    session.add(Payload(text: "after deadline"))
    session.maintain()
    pause.signal()
    try drain(session)
    try expect(session.history.map(\.title) == ["after deadline"], "one cleanup per deadline")
    try withFixture(file, sql: "CREATE TRIGGER blocked BEFORE INSERT ON vault BEGIN SELECT RAISE(FAIL,'busy'); END")
    try writer.write(Payload(text: "retry once"), to: board)
    session.poll()
    try drain(session)
    try expect(session.writeProblem != nil, "storage failure is not a successful capture")
    try withFixture(file, sql: "DROP TRIGGER blocked")
    session.poll(force: true)
    try drain(session)
    try expect(
        session.history.filter { $0.title == "retry once" }.count == 1 && session.writeProblem == nil,
        "retry same board after failure")
    session.prefs.protect = false
    session.add(Payload(text: "private", concealed: true))
    try drain(session)
    let secret = try unwrap(session.history.first?.id)
    try withFixture(file, sql: "CREATE TRIGGER blocked BEFORE DELETE ON vault BEGIN SELECT RAISE(FAIL,'busy'); END")
    session.prefs.protect = true
    session.prefs.maxItems = 1
    try expect(!session.history.contains(where: \.hidden), "protected items hidden before cleanup")
    try drain(session)
    try expect(session.policyFailed && prefs.bool(forKey: "retention.pending"), "retention remains pending on rollback")
    try withFixture(file, sql: "DROP TRIGGER blocked")
    session.applyPolicy()
    try drain(session)
    try expect(
        !session.policyFailed && session.history.count == 1 && !prefs.bool(forKey: "retention.pending"),
        "retry retention")
    try mustFail("confirmed cleanup removes payload") { try session.store.finish { _ = try $0.payload(secret) } }
    let id = try unwrap(session.history.first?.id)
    session.delete(id)
    try drain(session)
    try expect(session.canUndoDeletion && session.history.isEmpty, "undo offered only after deletion")
    session.undoDeletion()
    try drain(session)
    try expect(session.history.first?.id == id, "undo restores original id")
    session.prefs.maxItems = 100
    try drain(session)
    let chord = KeyChord(code: 83, flags: KeyChord.ctrl)
    let off = Folder(name: "Off", enabled: false, shortcut: chord)
    session.updateFolders([off])
    try session.setShortcut("pause", chord: chord)
    var enabled = off
    enabled.enabled = true
    session.updateFolders([enabled])
    try expect(session.keyErrors[off.hotKeyID] != nil, "re-enabled shortcut has a conflict owner")
    try expect(!chord.keyName.contains("#") && KeyChord(code: 106, flags: 0).keyName == "F16", "keypad and F16")
    let writes = session.folderWrites
    for i in 1...50 {
        enabled.name = "Save \(i)"
        session.updateFolders([enabled])
    }
    try drain(session)
    try expect(session.folderWrites - writes <= 2, "only one pending folder save")
    try session.finish()
    try expect(try lib.folders().first?.name == "Save 50", "latest folder reaches disk")
    prefs.set(Data("{}".utf8), forKey: "preferences.v1")
    for i in 1...35 { try lib.insert(Payload(text: "kept \(i)"), prefs: session.prefs) }
    let brokenPrefs = try Session(library: lib, board: .withUniqueName(), defaults: prefs, demo: true)
    try expect(
        brokenPrefs.recoveringPreferences && brokenPrefs.blocked && brokenPrefs.history.count > 30,
        "profile recovery never trims a healthy library")
    try expect(prefs.data(forKey: "preferences.damaged") == Data("{}".utf8), "preserve original preferences")
    brokenPrefs.restorePreferences()
    try expect(!brokenPrefs.readOnly && brokenPrefs.blocked, "reset requires explicit resume")
    try brokenPrefs.finish()
    try vault.remove("body/" + id.uuidString)
    let original = try Data(contentsOf: file)
    let recovery = try Library(Vault(url: file, key: key))
    try expect(
        recovery.recovering && recovery.unreadable == 1 && recovery.records.count == 35, "skip a single missing body")
    try mustFail("recovery cannot delete") { try recovery.clear() }
    let copy = directory.appendingPathComponent("recovered.sqlite")
    try recovery.exportReadable(to: copy)
    let reopened = try Library(Vault(url: copy, key: key))
    try expect(
        try !reopened.recovering && reopened.records.count == 35 && reopened.folders().count == 1,
        "export readable records and folders")
    try expect(try Data(contentsOf: file) == original, "recovery never changes source")
    try checkDeferredCleanup(directory)
    try checkRecoveryAfterOpen(directory)
    try checkLocalPaste()
    let previousLanguage = Language.current
    DispatchQueue.concurrentPerform(iterations: 1000) { i in
        Language.current = i.isMultiple(of: 2) ? .ru : .en
        precondition(["en", "ru"].contains(localized("ru", "en")))
    }
    Language.current = previousLanguage
    try expect(Language.current == previousLanguage, "switch language while a worker resolves messages")
    try checkRepresentations()
    try checkEditingAndSelection()
}

@MainActor
private func checkRepresentations() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var monitor = BoardMonitor(board)
    let prefs = Preferences()
    let item = NSPasteboardItem()
    item.setString("Hello", forType: .string)
    let other = NSPasteboardItem()
    other.setData(Data([42]), forType: BoardType("org.example.unknown"))
    board.clearContents()
    board.writeObjects([item, other])
    try mustFail("incomplete group rejected") { _ = try monitor.sample(board, active: nil, prefs: prefs) }
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let image = Flavor(BoardType.png.rawValue, Data([1]))
    let text = Flavor(BoardType.string.rawValue, Data("Acme".utf8))
    let link = Flavor(BoardType.URL.rawValue, Data("https://example.org/project".utf8))
    try lib.insert(Payload([[image], [text]]), prefs: prefs)
    let mixed = try unwrap(lib.records.first)
    try expect(
        mixed.matches(SearchWords("acme")) && !mixed.supportsPlain && mixed.objectCount == 2,
        "mixed copy indexed without flattening")
    var body = Payload([[text, link]], source: "one.app")
    let id = try unwrap(lib.insert(body, prefs: prefs, date: Date(timeIntervalSince1970: 1)))
    body.source = "two.app"
    try lib.insert(body, prefs: prefs, date: Date(timeIntervalSince1970: 2))
    let updated = try unwrap(lib.records.first)
    try expect(
        updated.id == id && updated.matches(SearchWords("Acme example.org/project two.app"))
            && !updated.matches(SearchWords("one.app")), "index URL and latest origin")
    try expect(
        try lib.payload(id).source == "two.app" && updated.date.timeIntervalSince1970 == 1
            && updated.copiedAt?.timeIntervalSince1970 == 2, "separate creation and copy dates")
    let html = Flavor(
        BoardType.html.rawValue,
        Data(
            "<html><script>hidden</script><body><p>HelloText</p><img src=\"https://example.org/image.png\"></body></html>"
                .utf8))
    try expect(Payload([[html]]).text == "HelloText", "offline HTML without scripts")
    let source = NSAttributedString(string: "HelloText")
    let bytes = try source.data(
        from: NSRange(location: 0, length: source.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
    try expect(Payload([[Flavor(BoardType.rtfd.rawValue, bytes)]]).text == "HelloText", "RTFD plain fallback")
    var limit = prefs
    limit.itemSize = 1
    let bytesAtLimit = String(repeating: "x", count: mebibyte)
    try expect(try lib.insert(Payload(text: bytesAtLimit), prefs: limit) != nil, "exact byte threshold")
    try mustFail("sum of all representations") {
        try lib.insert(Payload([[Flavor(BoardType.string.rawValue, Data(bytesAtLimit.utf8)), link]]), prefs: limit)
    }
    for (a, b) in [
        ("hsl(0 0% 50%)", "rgb(50% 50% 50%)"), ("hsl(210deg 50% 40%)", "#336699"),
        ("hsl(0.5turn 80% 50% / 25%)", "hsl(180 80 50 / 0.25)"),
    ] {
        let c = try unwrap(Swatch.parse(a, prefs: prefs)?.usingColorSpace(.sRGB))
        let d = try unwrap(Swatch.parse(b, prefs: prefs)?.usingColorSpace(.sRGB))
        try expect(
            abs(c.redComponent - d.redComponent) < 0.004 && abs(c.greenComponent - d.greenComponent) < 0.004
                && abs(c.blueComponent - d.blueComponent) < 0.004 && c.alphaComponent == d.alphaComponent, "sRGB \(a)")
    }
    for bad in ["rgb(1,,,2,3)", "rgb(1 2 3 0.5)", "rgb(1,2,3/0.4)", "rgb(1 2 3 /)", "hsl(100degdeg 10% 11%)"] {
        try expect(Swatch.parse(bad, prefs: prefs) == nil, "reject \(bad)")
    }
    try expect(
        try !Template.Plan("{{clipboard}").needsClipboard && Template.Plan("{{clipboard}}").needsClipboard,
        "shared placeholder plan")
    try expect(try Template.Plan("sample\n{{datte}}").warning?.contains("2") == true, "placeholder diagnostic line")
}

@MainActor
private func checkEditingAndSelection() throws {
    let board = NSPasteboard.withUniqueName()
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let shortcuts = Preferences()
    try lib.insert(Payload(text: "A"), prefs: shortcuts)
    let one = Snippet(name: "1", text: "Draft")
    let eleven = Snippet(name: "11", text: "Очень серьёзный ответ")
    try lib.saveFolders([Folder(name: " ", snippets: [one, eleven])])
    let session = try Session(library: lib, board: board, defaults: nil, demo: true)
    let editor = EditorState(session)
    editor.query = "11"
    try expect(editor.itemID == eleven.id && editor.item?.name == "11", "filter moves selection")
    editor.changeItem(one.id) { $0.text = "should never happen" }
    editor.query = "ответ очень"
    try expect(
        editor.visibleSnippets.map(\.id) == [eleven.id] && session.rows(.snippets, matching: editor.query).count == 1,
        "same word matching")
    editor.query = "absent"
    try expect(editor.item == nil && editor.itemID == nil, "empty results cannot edit")
    editor.query = "11"
    editor.changeItem(eleven.id) { $0.name = "Renamed" }
    try expect(editor.query.isEmpty && editor.itemID == eleven.id, "keep editing the renamed visible item")
    editor.query = "Renamed"
    editor.removeItem(eleven.id)
    try expect(editor.itemID == nil && editor.visibleSnippets.isEmpty, "remove last filtered result")
    editor.query = ""
    try expect(editor.item?.text == "Draft", "original draft unaffected")
    try expect(editor.folder?.displayName.isEmpty == false, "unnamed folder has menu label")
    var writer = BoardMonitor(board)
    try writer.write(Payload(text: "B"), to: board)
    let gate = DispatchSemaphore(value: 0)
    session.store.perform({ _ in _ = gate.wait(timeout: .now() + 2) }, completion: { _ in })
    session.poll()
    let panel = SearchPanel(session)
    panel.open(.history)
    func key(
        _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], char: String = "", repeatKey: Bool = false
    ) throws -> Bool {
        let event = try unwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.window.windowNumber, context: nil, characters: char,
                charactersIgnoringModifiers: char, isARepeat: repeatKey, keyCode: code))
        return panel.route(event)
    }
    let menu = NSMenu()
    let menus = Menus(session)
    session.afterCapture { menus.populate(menu, .history) }
    try expect(try key(36), "return waits for pending capture")
    gate.signal()
    try drain(session)
    try expect(board.string(forType: .string) == "B" && !panel.visible, "immediate return selected newest")
    try expect(
        menu.items.first(where: { $0.representedObject is Pick })?.title.hasSuffix("B") == true,
        "menu and panel see same committed capture")
    panel.open(.history)
    panel.searchFor("B")
    func buttons(in view: NSView) -> [NSButton] {
        view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap { buttons(in: $0) }
    }
    let clear = try unwrap(
        buttons(in: unwrap(panel.window.contentView)).first {
            $0.accessibilityLabel() == localized("Очистить поиск", "Clear search")
        })
    let startCount = board.changeCount
    try expect(panel.window.makeFirstResponder(clear), "clear button accepts focus")
    _ = try key(36)
    try drain(session)
    try expect(
        panel.visible && panel.count == 2 && clear.isHidden && board.changeCount == startCount,
        "return on clear button never selects a clip")
    _ = try key(125)
    let selected = panel.selectedItem
    session.add(Payload(text: "C"))
    try drain(session)
    try expect(panel.selectedItem == selected, "manual choice survives refresh")
    session.prefs.numbers = false
    session.prefs.numericShortcuts = true
    try expect(try !key(18, char: "1"), "digits are input without displayed numbers")
    session.prefs.numbers = true
    _ = try key(18, char: "1", repeatKey: true)
    try expect(panel.visible, "held digit cannot paste")
    try session.prefs.setModifier(.option, for: .remove)
    let event = try unwrap(
        NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: .option, timestamp: 0,
            windowNumber: panel.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 58))
    _ = panel.route(event)
    try expect(panel.actionTitle.contains(localized("Удалить", "Delete")), "footer matches destructive modifier")
    _ = try key(36, [.option, .command])
    try expect(panel.visible && board.string(forType: .string) == "B", "conflict preserves panel")
    panel.hide()
    for i in 1...15 { session.add(Payload(text: "line \(i)")) }
    try drain(session)
    panel.open(.history)
    _ = try key(126)
    try expect(try !key(18, char: "1") && panel.visible, "a digit never selects an offscreen numbered row")
    panel.hide()
    try session.finish()
}

@MainActor
private func checkLocalPaste() throws {
    let field = NSTextView()
    field.string = "early"
    field.setSelectedRange(NSRange(location: 0, length: 5))
    try expect(
        !PasteTarget.pasteLocally(in: field, expectedText: "later", cursor: nil) { _ in },
        "a rejected paste is never treated as accepted")
    try expect(
        !PasteTarget.pasteLocally(in: field, expectedText: "later", cursor: nil) {
            $0.insertText("lat", replacementRange: $0.selectedRange())
        }, "a truncated paste cannot remove the original")
    field.setSelectedRange(NSRange(location: 0, length: 3))
    try expect(
        PasteTarget.pasteLocally(in: field, expectedText: "later", cursor: 2) {
            $0.insertText("later", replacementRange: $0.selectedRange())
        } && field.selectedRange().location == 2, "a confirmed paste can position the caret")
}

@MainActor
private func checkDeferredCleanup(_ directory: URL) throws {
    let file = directory.appendingPathComponent("cleanup.sqlite")
    let key = SymmetricKey(size: .bits256)
    let name = "dev.wstrl.Clips.tests." + UUID().uuidString
    let prefs = try unwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    var p = Preferences()
    p.clearEvery = 300
    prefs.set(try JSONEncoder().encode(p), forKey: "preferences.v1")
    let lib = try Library(Vault(url: file, key: key))
    try lib.insert(Payload(text: "old"), prefs: p)
    let id = try unwrap(lib.insert(Payload(text: "repeat"), prefs: p))
    let copy = try unwrap(lib.records.first?.captureID)
    let session = try Session(library: lib, board: .withUniqueName(), defaults: prefs, demo: true)
    try withFixture(file, sql: "CREATE TRIGGER blocked BEFORE DELETE ON vault BEGIN SELECT RAISE(FAIL,'busy'); END")
    session.clear(scheduled: true)
    try drain(session)
    try expect(
        session.clearFailed && prefs.stringArray(forKey: "clearRetryIDs")?.count == 2,
        "failed purge remembers only original copies")
    try withFixture(file, sql: "DROP TRIGGER blocked")
    session.add(Payload(text: "repeat"))
    session.add(Payload(text: "new"))
    try drain(session)
    try expect(
        session.history.first(where: { $0.id == id })?.captureID != copy, "a duplicate has a new capture identity")
    session.delete(id, expected: copy)
    try drain(session)
    try expect(session.history.count == 3, "old deletion cannot erase a new copy")
    try session.finish()
    prefs.set(Date.distantPast, forKey: "clearDeadline")
    let restarted = try Session(
        library: Library(Vault(url: file, key: key)), board: .withUniqueName(), defaults: prefs, demo: true)
    try expect(
        restarted.history.map(\.title) == ["new", "repeat"] && !restarted.clearFailed,
        "restart only retries the original purge")
    try restarted.finish()
}

@MainActor
private func checkRecoveryAfterOpen(_ directory: URL) throws {
    let file = directory.appendingPathComponent("on-read.sqlite")
    let key = SymmetricKey(size: .bits256)
    let lib = try Library(Vault(url: file, key: key))
    try lib.insert(Payload(text: "intact"), prefs: Preferences())
    let id = try unwrap(lib.insert(Payload(text: "incomplete"), prefs: Preferences()))
    try withFixture(file, sql: "UPDATE vault SET data=x'00' WHERE id='body/\(id.uuidString)'")
    let initial = try Data(contentsOf: file)
    let session = try Session(
        library: Library(Vault(url: file, key: key)), board: .withUniqueName(), defaults: nil, demo: true)
    session.select(.history(id), pid: nil)
    try drain(session)
    try expect(
        session.readOnly && session.blocked && session.badRecords == 1 && session.history.map(\.title) == ["intact"],
        "body corruption found on first read triggers recovery")
    session.clear()
    try session.finish()
    try expect(try Data(contentsOf: file) == initial, "late corruption recovery keeps the original database")
}
