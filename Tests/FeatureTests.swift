import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import UniformTypeIdentifiers

@MainActor
func checkNewFeatures() throws {
    try checkLanguages()
    try checkPersianPanel()
    try checkCaptureQueue()
    try checkFilters()
    try checkCopies()
    try checkSnippetKeys()
}

private func checkLanguages() throws {
    let saved = Language.current
    defer { Language.current = saved }
    try expect(Language.supported.count == 9 && Language.catalogs.count == 9, "all nine catalogs packaged")
    try expect(Language.resolve(["fr-CA", "de-AT", "ru"]) == .de, "preferred supported language")
    try expect(Language.resolve(["zh-CN"]) == .zhHans && Language.resolve(["pt-PT"]) == .ptBR, "regional aliases")
    try expect(Language.resolve(["fa-IR"]) == .fa, "Persian locale")
    Language.current = .fa
    try expect(Language.rtl && formatBytes(23).contains("۲۳"), "Persian direction and short numbers")
    try expect(tr("xml.invalid.element", 3, "test").contains("\u{2068}test\u{2069}"), "bidirectional parameters")
    Language.current = .en
    try expect(!Language.rtl && formatBytes(23).contains("23"), "restore left to right")
    try expect(Language.resolve(["xx"]) == .en, "English fallback")
    try expect(
        [1, 2, 5, 11, 21, 24, 112].map(Language.uk.plural) == ["one", "few", "many", "many", "one", "few", "many"],
        "Ukrainian plurals")
    let base = try unwrap(Language.catalogs[.en])
    if let flag = CommandLine.arguments.firstIndex(of: "--sources") {
        let path = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
        let files = try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        let literal = try NSRegularExpression(pattern: #"\btr\(\s*"([^"\\]+)"\s*[,)]"#)
        var references = Set<String>()
        for file in files {
            let code = try String(contentsOf: file, encoding: .utf8)
            for match in literal.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                references.insert((code as NSString).substring(with: match.range(at: 1)))
            }
        }
        let missing = references.subtracting(base.keys)
        try expect(!references.isEmpty && missing.isEmpty, "catalog lacks " + missing.sorted().joined(separator: ", "))
    }
    let token = try NSRegularExpression(pattern: "\\{[0-9]+\\}")
    func parameters(_ value: String) -> [String] {
        token.matches(in: value, range: NSRange(value.startIndex..., in: value)).map {
            (value as NSString).substring(with: $0.range)
        }.sorted()
    }
    for language in Language.allCases {
        var p = Preferences()
        p.language = language
        let data = try JSONEncoder().encode(p)
        let raw = try unwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        try expect(["automatic", "ru", "en"].contains(raw["language"] as? String ?? ""), "legacy wire language")
        try expect(try JSONDecoder().decode(Preferences.self, from: data) == p, "preferences round trip")
        let portable = PortableSettings(p)
        let archive = try JSONEncoder().encode(portable)
        let restored = try JSONDecoder().decode(PortableSettings.self, from: archive)
        try expect(
            restored.apply(to: Preferences(), replace: true, trusted: true).language == language, "archive language")
        if language == .fa {
            let encoded = try unwrap(JSONSerialization.jsonObject(with: archive) as? [String: Any])
            try expect(
                raw["interfaceLanguage"] == nil && encoded["language"] as? String == "automatic",
                "1.1.3 can read Persian preferences and pending imports")
        }
        if language == .automatic { continue }
        Language.current = language
        let table = try unwrap(Language.catalogs[language])
        try expect(table.keys == base.keys && table.values.allSatisfy { !$0.isEmpty }, "complete catalog")
        try expect(base.allSatisfy { parameters($0.value) == parameters(table[$0.key] ?? "") }, "parameter parity")
        try expect(tr("xml.invalid.element", 3, "{0}").contains("{0}"), "parameters are never interpolated twice")
        let contents = language.name + "\r\n" + tr("privacy") + " 🐳 <b>&</b> {{cursor}}"
        let f = Folder(name: language.name, snippets: [Snippet(name: language.name, text: contents)])
        try expect(try SnippetXML.decode(SnippetXML.encode([f])).first?.equivalent(to: f) == true, "multilingual XML")
    }
}

@MainActor
private func checkCaptureQueue() throws {
    let board = NSPasteboard.withUniqueName()
    let s = try Session(
        library: Library(Vault(key: SymmetricKey(size: .bits256))), board: board, defaults: nil, demo: true)
    defer { try? s.finish() }
    var writer = BoardMonitor(board)
    func capture(_ body: Payload) throws {
        try writer.write(body, to: board)
        s.poll()
    }
    for rule in DuplicateRule.allCases {
        s.prefs.duplicates = rule
        s.beginCollection()
        try capture(Payload(text: "город"))
        try capture(Payload(text: "город"))
        try capture(Payload(text: "hidden", concealed: true))
        var excluded = Payload(text: "ignore")
        excluded.source = "com.apple.Passwords"
        try capture(excluded)
        try capture(Payload(text: "улица"))
        s.finishCollection()
        try drain(s)
        try expect(
            s.pasteQueue?.total == 3 && s.pasteQueue?.collecting == false,
            "collect allowed copies independently of history")
        for (i, text) in ["город", "город", "улица"].enumerated() {
            s.nextPaste(pid: 10)
            try drain(s)
            try expect(board.string(forType: .string) == text && s.pasteQueue?.position == i, "collected order")
        }
        let count = board.changeCount
        s.nextPaste(pid: 20, step: .back)
        try drain(s)
        try expect(board.changeCount == count && s.pasteQueue?.atEnd == true, "different app cannot overwrite")
        s.nextPaste(pid: 20, confirmSwitch: true, step: .back)
        try drain(s)
        try expect(board.string(forType: .string) == "город", "back")
        s.nextPaste(pid: 20, step: .repeatCurrent)
        try drain(s)
        try expect(s.pasteQueue?.position == 1, "repeat keeps position")
        let previous = board.changeCount
        s.nextPaste(pid: 20, step: .skip)
        try expect(
            s.pasteQueue?.position == 2 && s.pasteQueue?.prepared == false && board.changeCount == previous,
            "skip without writing")
        s.nextPaste(pid: 20)
        try writer.write(Payload(text: "outside"), to: board)
        try drain(s)
        try expect(board.string(forType: .string) == "outside" && s.pasteQueue?.prepared == false, "racing copy wins")
        s.cancelQueue()
        try expect(s.pasteQueue == nil, "release collected payloads")
    }
    var q = PasteQueue([], destination: nil)
    q.collecting = true
    for _ in 0..<256 { try q.append(Payload(text: "x"), prefs: s.prefs) }
    try mustFail("collection count cap") { try q.append(Payload(text: "x"), prefs: s.prefs) }
    s.beginCollection()
    s.togglePause()
    try capture(Payload(text: "paused"))
    s.beginCollection()
    try expect(s.pasteQueue == nil, "pause stops capture")
    s.togglePause()
    s.beginCollection()
    try capture(Payload(text: "clear me"))
    s.suspend(Notification(name: NSWorkspace.screensDidSleepNotification))
    try expect(s.pasteQueue == nil, "lock clears collection")
    s.resume(Notification(name: NSWorkspace.screensDidWakeNotification))
    try drain(s)
    try expect(
        !s.history.contains(where: { ["ignore", "hidden", "paused"].contains($0.title) }), "sensitive captures excluded"
    )
}

@MainActor
private func checkFilters() throws {
    let l = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let prefs = Preferences()
    var hello = Payload(text: "привет")
    hello.source = "test.app"
    try l.insert(hello, prefs: prefs)
    let id = try unwrap(l.records.first?.captureID)
    try l.setPinned(true, captureID: id, prefs: prefs)
    for str in ["hello", "місто", "ghbdtn", "vs cnj"] { try l.insert(Payload(text: str), prefs: prefs) }
    try l.insert(
        Payload([
            [
                Flavor(BoardType.string.rawValue, Data("link".utf8)),
                Flavor(BoardType.URL.rawValue, Data("https://example.org".utf8)),
            ]
        ]), prefs: prefs)
    let s = try Session(library: l, board: .withUniqueName(), defaults: nil, demo: true)
    defer { try? s.finish() }
    let snap = s.snapshot
    func find(_ term: String, _ filter: HistoryFilter = HistoryFilter(), composing: Bool = false) -> SearchResult {
        snap.search(.main, query: term, filter: filter, composing: composing)
    }
    let filter = HistoryFilter(source: "test.app", kind: .text, period: .today, pinnedOnly: true)
    try expect(find("ghbdtn").suggestion == nil && find("ghbdtn").rows.first?.title == "ghbdtn", "literal priority")
    try expect(find("ghbdtn", filter).suggestion == "привет", "physical keys with all filters")
    try expect(find("РУДДЩ").suggestion == "hello", "reverse layout")
    try expect(find("vscnj").suggestion == "місто", "Ukrainian layout")
    try expect(SearchSnapshot.layoutAlternatives("місто").contains("vscnj"), "reverse Ukrainian layout")
    try expect(find("ghbdtn", filter, composing: true).rows.isEmpty, "no conversion during composition")
    for term in ["aаa", "www.example.com", "https://example.org", "123", "id123", "a_b", "テスト", "中文输入"] {
        try expect(SearchSnapshot.layoutAlternatives(term).isEmpty, "non-keyboard input unchanged")
    }
    try expect(find("", HistoryFilter(source: "", kind: .url)).rows.count == 1, "unknown app link")
    try expect(find("", HistoryFilter(period: .yesterday)).rows.isEmpty, "date restriction")
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = try unwrap(TimeZone(identifier: "America/New_York"))
    let date = try unwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 15)))
    let today = CopyPeriod.today.range(now: date, calendar: cal)
    try expect(
        today.upperBound.timeIntervalSince(today.lowerBound) == 23 * 3600 && !today.contains(today.upperBound),
        "DST half-open day")
    try expect(CopyPeriod.yesterday.range(now: date, calendar: cal).upperBound == today.lowerBound, "adjacent days")
    let week = CopyPeriod.week.range(now: date, calendar: cal)
    try expect(
        CopyPeriod.custom(date, week.lowerBound).range(now: date, calendar: cal) == week, "inclusive local range")
    let panel = SearchPanel(s)
    panel.open(.history, selecting: true)
    for code: UInt16 in [49, 125, 49] {
        let event = try unwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
        try expect(panel.route(event), "select with keyboard")
    }
    let order = panel.marked
    panel.setFilter(filter)
    try expect(panel.count == 1 && order.count == 2 && order == panel.marked, "filter preserves hidden marks")
    panel.setFilter(HistoryFilter())
    try expect(panel.marked == order && panel.count == s.history.count, "reset preserves order")
    panel.hide()
}
private func codeImage(_ strings: [String]) -> Data {
    let bounds = CGRect(x: 0, y: 0, width: 900, height: 460)
    var scene = CIImage(color: .white).cropped(to: bounds)
    for (i, s) in strings.enumerated() {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(s.utf8)
        code.correctionLevel = "M"
        let layer = code.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let x = 225 + 450 * CGFloat(i) - layer.extent.width / 2
        let y = 230 - layer.extent.height / 2
        let moved = layer.transformed(by: CGAffineTransform(translationX: x, y: y))
        scene = moved.composited(over: scene)
    }
    let bitmap = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(
        scene, from: bounds)!
    let buffer = NSMutableData()
    let dest = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, bitmap, nil)
    precondition(CGImageDestinationFinalize(dest))
    return buffer as Data
}

@MainActor
private func checkCopies() throws {
    var p = Preferences()
    p.ocr = false
    p.thumbnails = false
    let l = try Library(Vault(key: SymmetricKey(size: .bits256)))
    for values in [[], ["CLIPS SAMPLE 01"], ["CLIPS SAMPLE 02", "CLIPS SAMPLE 03"]] {
        let image = codeImage(values)
        let payload = Payload([
            [Flavor(BoardType.string.rawValue, Data("ignore".utf8))], [Flavor(BoardType.png.rawValue, image)],
        ])
        try expect(
            try CopyAction.qr(1).values(payload, prefs: p).sorted() == values, "Vision reads only the requested image")
        try mustFail("non-image QR") { _ = try CopyAction.qr(0).values(payload, prefs: p) }
        try l.insert(payload, prefs: p)
    }
    try mustFail("unreadable QR") {
        _ = try CopyAction.qr(0).values(Payload([[Flavor(BoardType.png.rawValue, Data([0, 1]))]]), prefs: p)
    }
    try mustFail("hidden edit") { _ = try CopyAction.edit.values(Payload(text: "private", concealed: true), prefs: p) }
    try l.insert(
        Payload([
            [
                Flavor(BoardType.string.rawValue, Data("original".utf8)),
                Flavor(BoardType.html.rawValue, Data("<b>original</b>".utf8)),
            ]
        ]), prefs: p)
    let pin = try unwrap(l.records.first?.captureID)
    try l.setPinned(true, captureID: pin, prefs: p)
    try l.insert(Payload([[Flavor(BoardType.png.rawValue, codeImage(["STANDALONE"]))]]), prefs: p)
    let board = NSPasteboard.withUniqueName()
    let s = try Session(library: l, board: board, defaults: nil, demo: true)
    defer { try? s.finish() }
    s.prefs.ocr = false
    s.prefs.thumbnails = false
    let initial = s.history
    let clip = try unwrap(initial.first(where: { $0.captureID == pin }))
    let qr = try unwrap(initial.first(where: { $0.imageItems == [1] }))
    let picker = SearchPanel(s)
    picker.open(.history)
    let textMenu = try unwrap(picker.contextual(0))
    let imageMenu = try unwrap(picker.contextual(1))
    let groupMenu = try unwrap(picker.contextual(2))
    let title = CopyAction.qr(0).title
    try expect(
        textMenu.item(withTitle: CopyAction.edit.title) != nil && textMenu.item(withTitle: title) == nil,
        "edit action only for editable payload")
    try expect(
        imageMenu.item(withTitle: CopyAction.edit.title) == nil && imageMenu.item(withTitle: title)?.tag == 0,
        "standalone image actions with OCR and previews disabled")
    try expect(groupMenu.item(withTitle: title)?.tag == 1, "QR action addresses original image within a group")
    picker.hide()
    func key(_ panel: CopyPanel, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
        let event = try unwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
        return panel.window.route?(event) == true
    }
    func ready() throws -> CopyPanel {
        let panel = try unwrap(s.copyPanel)
        let until = Date().addingTimeInterval(10)
        while !panel.ready && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        try expect(panel.ready, "async copy reached preview")
        return panel
    }
    let before = board.changeCount
    s.openCopy(clip, action: .edit, pid: nil)
    let edit = try ready()
    try expect(edit.text.string == "original" && edit.text.allowsUndo && !edit.text.isRichText, "plain editable copy")
    edit.text.string = "modified\ntext"
    try expect(try !key(edit, 36) && s.copyPanel === edit, "Return stays in the multiline editor")
    try expect(try key(edit, 53), "Escape cancels copy")
    try expect(s.copyPanel == nil && board.changeCount == before, "cancel leaves clipboard intact")
    s.openCopy(clip, action: .edit, pid: nil)
    let again = try ready()
    again.text.string = "modified\ntext"
    again.submit(copyOnly: true)
    s.poll()
    try drain(s)
    try expect(
        board.string(forType: .string) == "modified\ntext" && s.history == initial && clip.isPinned,
        "edit preserves pin and original")
    s.openCopy(clip, action: .edit, pid: nil)
    let confirmed = try ready()
    confirmed.text.string = "via keyboard"
    try expect(
        try key(confirmed, 36, .command) && s.copyPanel == nil && board.string(forType: .string) == "via keyboard",
        "Command Return confirms a manual paste")
    var writer = BoardMonitor(board)
    s.openCopy(qr, action: .qr(1), pid: nil)
    try writer.write(Payload(text: "outside"), to: board)
    let result = try ready()
    try expect(result.text.string.hasPrefix("CLIPS SAMPLE") && !result.text.isEditable, "QR preview")
    result.submit(copyOnly: true)
    try expect(board.string(forType: .string) == "outside" && s.history == initial, "no automatic write or race")
    result.close()
    s.openCopy(qr, action: .qr(1), pid: nil)
    s.copyPanel?.close()
    try drain(s)
    try expect(s.copyPanel == nil && board.string(forType: .string) == "outside", "cancel in flight")
    s.openCopy(clip, action: .edit, pid: nil)
    s.suspend(Notification(name: NSWorkspace.willSleepNotification))
    try expect(s.copyPanel == nil, "lock dismisses private UI")
}

@MainActor
private func checkSnippetKeys() throws {
    let v = try Vault(key: SymmetricKey(size: .bits256))
    let l = try Library(v)
    let one = Snippet(name: "A", text: "AA{{cursor}}BB", macros: true)
    let two = Snippet(name: "B", text: "two")
    let key = KeyChord(code: 14, flags: KeyChord.ctrl | KeyChord.opt)
    let other = KeyChord(code: 15, flags: key.flags)
    let folder = Folder(name: "F", shortcut: other, snippets: [one, two])
    try l.saveFolders([folder])
    let s = try Session(library: l, board: .withUniqueName(), defaults: nil, demo: true)
    try s.setShortcut(one.hotKeyID, chord: key)
    try mustFail("conflict with snippet") { try s.setShortcut(two.hotKeyID, chord: key) }
    try mustFail("conflict with global") { try s.setShortcut(one.hotKeyID, chord: KeyChord.standard["main"]) }
    try mustFail("conflict with folder") { try s.setShortcut(one.hotKeyID, chord: other) }
    try mustFail("system shortcut") { try s.setShortcut(one.hotKeyID, chord: KeyChord(code: 49, flags: KeyChord.cmd)) }
    try mustFail("reverse conflict") { try s.setShortcut("pause", chord: key) }
    let xml = try SnippetXML.encode(s.folders)
    let imported = try SnippetXML.decode(xml)
    try expect(
        imported[0].snippets[0].shortcut == key && imported[0].snippets[0].id != one.id,
        "XML keeps explicitly imported key with new identity")
    let merge = FolderMerge(existing: s.folders, incoming: imported, shortcuts: s.prefs.shortcuts, keepDuplicates: true)
    try expect(
        merge.omitted.count == 2 && merge.folders.last?.snippets.first?.shortcut == nil,
        "conflicting imported keys omitted")
    let editor = EditorState(s)
    editor.duplicate(one.id)
    try expect(editor.item?.id != one.id && editor.item?.shortcut == nil, "duplicate never inherits shortcut")
    editor.changeItem(one.id) { $0.enabled = false }
    try expect(s.shortcutOwner(key, except: "pause") == nil, "disable releases shortcut")
    editor.changeItem(one.id) { $0.enabled = true }
    s.select(.snippet(one.id), pid: nil)
    try drain(s)
    try expect(s.board.string(forType: .string) == "AABB", "snippet macros and manual paste")
    try s.finish()
    let reopened = try Session(library: Library(v), board: .withUniqueName(), defaults: nil, demo: true)
    defer { try? reopened.finish() }
    try expect(reopened.shortcut(for: one.hotKeyID) == key, "shortcut survives restart")
    try reopened.setShortcut(one.hotKeyID, chord: nil)
    try expect(reopened.shortcut(for: one.hotKeyID) == nil, "remove shortcut")
    try reopened.setShortcut(two.hotKeyID, chord: key)
    EditorState(reopened).removeItem(two.id)
    try expect(reopened.shortcutOwner(key, except: "main") == nil, "delete releases shortcut")
}

@MainActor
private func checkPersianPanel() throws {
    let saved = Language.current
    let board = NSPasteboard.withUniqueName()
    let library = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let body = Payload(text: "پروژهٔ Clips 1.1.4 · سلام ۱۲۳")
    let id = try unwrap(library.insert(body, prefs: Preferences()))
    let s = try Session(library: library, board: board, defaults: nil, demo: true)
    let panel = SearchPanel(s)
    defer {
        panel.hide()
        try? s.finish()
        Language.current = saved
    }
    for language: Language in [.en, .fa, .en] {
        s.prefs.language = language
        panel.open(.history)
        panel.searchFor("سلام")
        try spinUntil { panel.selectedItem == .history(id) }
        let box = try unwrap(panel.window.contentView)
        box.layoutSubtreeIfNeeded()
        let field = try unwrap(box.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
        let glass = try unwrap(box.subviews.compactMap { $0 as? NSImageView }.first)
        try expect(
            field.frame.width > 100 && (glass.frame.midX > field.frame.midX) == (language == .fa),
            "search controls mirror after language changes")
        try expect(field.stringValue == "سلام" && panel.count == 1, "Persian filter and selection")
        let table = try unwrap(box.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let cell = try unwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let text = try unwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("سلام") })
        let picture = try unwrap(cell.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden })
        picture.image = NSImage(size: NSSize(width: 8, height: 8))
        try expect(try panel.route(stroke(53)), "Esc handles Persian search")
        panel.hide()
        try expect(
            picture.image == nil && text.stringValue.isEmpty && cell.toolTip == nil
                && cell.accessibilityLabel()?.contains("سلام") != true, "cached rows discard images and text on close")
    }
    try expect(try library.payload(id) == body, "UI direction never rewrites the copy")
}
