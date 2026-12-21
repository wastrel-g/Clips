import AppKit
import CryptoKit

@MainActor
func checkActionInterface(_ dir: URL) throws {
    let board = NSPasteboard.withUniqueName()
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let l = try Library(vault)
    var prefs = Preferences()
    prefs.protect = false
    let png = try ImageFormat.png.encode(fixtureImage(w: 84, h: 42, alpha: true))
    let image = Flavor(BoardType.png.rawValue, png)
    let link = "https://example.org/a?x=%20&utm_medium=social&a=1#test"
    let grouped = Payload([
        [Flavor(BoardType.string.rawValue, Data("aa,\"b\"\nx".utf8))], [image],
        [Flavor(BoardType.URL.rawValue, Data(link.utf8))],
    ])
    let json = #"{"number":100000000000000000000,"number":"\u0061"}"#
    let id = try unwrap(l.insert(grouped, prefs: prefs))
    let jsonID = try unwrap(l.insert(Payload(text: json), prefs: prefs))
    let url = dir.appendingPathComponent("drag.txt")
    try Data("drag".utf8).write(to: url)
    let fileID = try unwrap(
        l.insert(Payload([[Flavor(BoardType.fileURL.rawValue, url.dataRepresentation)]]), prefs: prefs))
    let hidden = try unwrap(l.insert(Payload(text: "hidden", concealed: true), prefs: prefs))
    try mustFail("drag excludes concealed") { _ = try l.drag([hidden], prefs: prefs) }
    try l.delete(hidden)
    let s = try Session(library: l, board: board, defaults: nil, demo: true)
    s.prefs.monoPreview = true
    let panel = SearchPanel(s)
    panel.open(.history)
    let count = board.changeCount
    let file = try panel.prepareDrag(0)
    try expect(file.value(0, type: .fileURL) == url.dataRepresentation, "offer a file reference")
    try FileManager.default.removeItem(at: url)
    try expect(file.value(0, type: .fileURL) == nil, "missing file withdrawn before drop")
    try mustFail("drag missing file") { _ = try panel.prepareDrag(0) }
    try expect(s.history[0].id == fileID, "failed drag does not remove a record")
    let offer = try panel.prepareDrag(2)
    try deliverTestDrag(offer)
    let destination = NSPasteboard.withUniqueName()
    defer { destination.releaseGlobally() }
    destination.clearContents()
    try expect(try destination.writeObjects(offer.objects()), "AppKit accepts multi-object promise")
    let items = try unwrap(destination.pasteboardItems)
    try expect(
        items.count == 3 && items[0].string(forType: .string) == "aa,\"b\"\nx" && items[1].data(forType: .png) == png
            && items[2].string(forType: .URL) == link, "drag preserves objects")
    panel.finishDrag([])
    try expect(panel.visible && board.changeCount == count, "cancel keeps picker and clipboard")
    offer.cancel()
    try expect(offer.value(1, type: .png) == nil, "revoke promises")
    try expect(try panel.route(stroke(125)) && panel.selectedItem == .history(jsonID), "keyboard target")
    try expect(
        try panel.route(stroke(24, mods: .command)) && panel.lineHeight == 35 && panel.selectedItem == .history(jsonID),
        "zoom keeps selection")
    for _ in 0..<8 { _ = try panel.route(stroke(24, mods: [.command, .shift])) }
    try expect(s.prefs.fontStep == 6 && panel.lineHeight == 50, "upper scale limit")
    try expect(try panel.route(stroke(27, mods: .command)) && s.prefs.fontStep == 5, "zoom out")
    try expect(try panel.route(stroke(29, mods: .command)) && s.prefs.fontStep == 0 && panel.lineHeight == 32, "reset")
    func menuForCurrent() throws -> NSMenu {
        let menu = try unwrap(panel.contextual(panel.selection))
        let smart = try unwrap(menu.item(withTitle: tr("action.smart"))?.submenu)
        try spinUntil({ smart.items.first?.title != tr("updating.results") })
        return smart
    }
    func invoke(_ menu: NSMenu, _ title: String) throws {
        let item = try unwrap(menu.item(withTitle: title))
        let action = try unwrap(item.action)
        try expect(NSApp.sendAction(action, to: item.target, from: item), "live menu target " + title)
    }
    func ready() throws -> CopyPanel {
        let active = try unwrap(s.copyPanel)
        try spinUntil({ active.ready })
        return active
    }
    let smart = try menuForCurrent()
    let blockDecoder = DispatchSemaphore(value: 0)
    s.media.queue.async { _ = blockDecoder.wait(timeout: .now() + 10) }
    let jsonMenu = try unwrap(smart.item(withTitle: "JSON")?.submenu)
    try invoke(jsonMenu, tr("json.pretty"))
    let pretty = try ready()
    blockDecoder.signal()
    try expect(
        pretty.text.string.contains("\n") && pretty.text.font?.isFixedPitch == true && board.changeCount == count,
        "JSON preview in shared panel, no premature write")
    try expect(
        try pretty.window.route?(stroke(53)) == true && panel.visible && panel.selectedItem == .history(jsonID),
        "Esc restores selected row")
    try expect(try panel.route(stroke(49)), "keyboard preview")
    let plain = try ready()
    try expect(plain.text.string == json, "preview preserves JSON")
    plain.close()
    try expect(try panel.route(stroke(125)) && panel.selectedItem == .history(id), "group selection")
    let group = try menuForCurrent()
    try expect(group.items.count == 3, "object choice")
    func submenu(_ i: Int) throws -> NSMenu {
        let child = try unwrap(group.items[i].submenu)
        child.delegate?.menuNeedsUpdate?(child)
        return child
    }
    let picture = try submenu(1)
    try expect(picture.item(withTitle: tr("text.change")) == nil, "only applicable operations")
    try invoke(picture, tr("image.convert"))
    let resizing = try unwrap(s.copyPanel)
    try drain(s)
    try expect(!resizing.ready, "warning before conversion")
    resizing.render(recipe: ImageRecipe(format: .webp, edge: 42))
    let webp = try ready()
    try expect(webp.result?.image?.width == 42 && webp.result?.image?.height == 21, "image action on second object")
    webp.close()
    try invoke(try submenu(2), tr("link.clean"))
    let clean = try ready()
    try expect(
        clean.text.string == "https://example.org/a?x=%20&a=1#test" && clean.result?.source == link,
        "unchanged source visible")
    clean.submit(copyOnly: true)
    try expect(
        board.string(forType: .string) == "https://example.org/a?x=%20&a=1#test" && !panel.visible,
        "copy after confirmation")
    try s.store.finish { lib in try expect(try lib.payload(id) == grouped, "all original representations retained") }
    for (code, lang) in [
        (json, SyntaxPreview.Language.json), ("<b>test</b>", .html), ("def example():\n    return 'x'", .python),
        ("func demo() { let n = 1 }", .swift), ("const f = () => true;", .javascript),
    ] {
        try expect(
            try SyntaxPreview.language(code) == lang && !SyntaxPreview.tokens(code).isEmpty,
            "local syntax classification")
    }
    try expect(
        try SyntaxPreview.tokens("ordinary prose").isEmpty
            && SyntaxPreview.tokens(String(repeating: json, count: 5000)).isEmpty, "fallback and work limit")
    let saved = SavedFilter(name: "JSON", query: "number", criteria: HistoryFilter(period: .today))
    s.organize(.save(saved))
    try drain(s)
    panel.open(.history)
    let menu = panel.filterMenu()
    let savedMenu = try unwrap(menu.item(withTitle: tr("filter.saved"))?.submenu)
    try invoke(savedMenu, "JSON")
    try expect(panel.count == 1 && panel.selectedItem == .history(jsonID), "saved query and period from filter menu")
    try invoke(menu, tr("reset.all"))
    try expect(panel.count == 3, "reset saved query and filters")
    try checkPickerEvents(panel, session: s, expected: json)
    s.prefs.protect = false
    s.prefs.ocr = false
    s.prefs.thumbnails = false
    let sample = "Сосна 🌲 東京"
    let examples = Payload(
        (cleanupExamples.map(\.0) + [sample]).map {
            [Flavor(BoardType.string.rawValue, Data($0.utf8))]
        })
    let start = board.changeCount
    s.add(examples)
    try drain(s)
    panel.open(.history)
    let options = try menuForCurrent()
    try expect(options.items.count == 7, "select a specific copy in a mixed text group")
    func optionsFor(_ i: Int) throws -> NSMenu {
        let menu = try unwrap(options.items[i].submenu)
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu
    }
    for (i, action) in Cleanup.allCases.enumerated() {
        let commands = try unwrap(try optionsFor(i).item(withTitle: tr("clean.title"))?.submenu)
        try invoke(commands, action.title)
        let result = try ready()
        try expect(result.text.string == cleanupExamples[i].1, "cleanup action through AppKit")
        try expect(try result.window.route?(stroke(53)) == true && panel.visible, "cancel each cleanup preview")
    }
    try invoke(try optionsFor(6), tr("qr.text"))
    let codePanel = try ready()
    let encoded = try unwrap(codePanel.result?.image)
    let destinationURL = dir.appendingPathComponent("saved-code.png")
    codePanel.saveResult(to: dir.appendingPathComponent("missing-dir/no-file.png"))
    try spinUntil({ codePanel.ready })
    try expect(board.changeCount == start && codePanel.window.isVisible, "failed save retains preview and clipboard")
    codePanel.saveResult(to: destinationURL)
    try spinUntil({ s.copyPanel == nil })
    try expect(try Data(contentsOf: destinationURL) == encoded.bytes && board.changeCount == start, "save QR as PNG")
    let finder = Payload([[Flavor(BoardType.fileURL.rawValue, destinationURL.dataRepresentation)]])
    s.add(finder)
    try drain(s)
    panel.open(.history)
    let fileOptions = try menuForCurrent()
    try invoke(fileOptions, tr("image.convert"))
    let resize = try unwrap(s.copyPanel)
    try drain(s)
    resize.render(recipe: ImageRecipe(format: .png, edge: 148))
    try spinUntil({ resize.ready })
    resize.saveResult(to: destinationURL)
    try spinUntil({ resize.ready })
    try expect(
        try Data(contentsOf: destinationURL) == encoded.bytes && board.changeCount == start && resize.window.isVisible,
        "do not overwrite the source when saving a converted image")
    resize.close()
    try invoke(fileOptions, tr("read.qr.code"))
    let reader = try ready()
    try expect(reader.text.string == sample, "read the generated QR through the menu")
    reader.submit(copyOnly: true)
    try expect(board.string(forType: .string) == sample, "copy the selected QR value")
    s.add(Payload(text: "vscnj"))
    try drain(s)
    panel.open(.history)
    let layouts = try unwrap(try menuForCurrent().item(withTitle: tr("layout.fix"))?.submenu)
    try invoke(layouts, SmartAction.layout(.en, .uk).title)
    let fixed = try ready()
    let stack = try unwrap(fixed.window.contentView as? NSStackView)
    let keyboards = try unwrap(stack.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
    try expect(fixed.text.string == "мисто" && keyboards.itemTitles == ["Mac", "PC"], "choose only distinct results")
    keyboards.selectItem(withTitle: "PC")
    try expect(keyboards.sendAction(keyboards.action, to: keyboards.target), "choose the PC layout in preview")
    try spinUntil({ fixed.ready })
    try expect(fixed.text.string == "місто" && board.string(forType: .string) == sample, "preview before copy")
    fixed.submit(copyOnly: true)
    try expect(board.string(forType: .string) == "місто" && s.history.first?.title == "vscnj", "keep original input")
    try checkPreviewLifecycle(s, image: unwrap(s.history.first { $0.id == id }), text: unwrap(s.history.first))
    try s.finish()
}

@MainActor
private func checkPreviewLifecycle(_ session: Session, image: Clip, text: Clip) throws {
    let count = session.board.changeCount
    let blocked = DispatchSemaphore(value: 0)
    session.media.queue.async { _ = blocked.wait(timeout: .now() + 10) }
    defer { blocked.signal() }
    session.openCopy(image, action: .smart(.preview, 1), pid: nil)
    try drain(session)
    let delayed = try unwrap(session.copyPanel)
    try expect(!delayed.ready && delayed.result == nil, "image preview waits for the image worker")
    try expect(try delayed.window.route?(stroke(53)) == true && session.copyPanel == nil, "cancel before decoding")
    session.openCopy(text, action: .smart(.preview, 0), pid: nil)
    let next = try unwrap(session.copyPanel)
    try spinUntil({ next.ready })
    blocked.signal()
    session.media.queue.sync {}
    try drain(session)
    try expect(
        delayed.result == nil && next.text.string == text.title && session.copyPanel === next,
        "late pixels cannot replace the next text selection")
    session.suspend(Notification(name: NSWorkspace.willSleepNotification))
    try expect(session.copyPanel == nil && next.result == nil && next.text.string.isEmpty, "sleep clears the preview")
    session.resume(Notification(name: NSWorkspace.didWakeNotification))
    session.openCopy(image, action: .smart(.preview, 1), pid: nil)
    let loaded = try unwrap(session.copyPanel)
    try spinUntil({ loaded.ready })
    try expect(loaded.result?.preview != nil && loaded.result?.original?.items.count == 1, "one image ready")
    try session.setMemoryOnly(true)
    try expect(
        session.copyPanel == nil && loaded.result == nil && session.history.isEmpty,
        "a preview cannot cross into temporary history")
    try session.setMemoryOnly(false)
    session.openCopy(text, action: .smart(.preview, 0), pid: nil)
    let closing = try unwrap(session.copyPanel)
    session.clear()
    try drain(session)
    try expect(
        session.copyPanel == nil && closing.result == nil && closing.text.string.isEmpty
            && session.history.isEmpty && session.board.changeCount == count,
        "cleanup prevents late previews and writes")
}

// Exercise lazy data provision across the pasteboard server, with an
// independent receiver rather than an in-process read of the original items.
@MainActor
private func testDraggingBoard(_ token: UUID) -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("dev.wstrl.Clips.tests.drag." + token.uuidString))
}

@MainActor
private func deliverTestDrag(_ offer: DragOffer) throws {
    let token = UUID()
    let destination = testDraggingBoard(token)
    defer { destination.releaseGlobally() }
    destination.clearContents()
    try expect(try destination.writeObjects(offer.objects()), "send promised representations to another process")
    let reader = Process()
    reader.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    reader.arguments = ["--read-test-drag", token.uuidString]
    try reader.run()
    defer { if reader.isRunning { reader.terminate() } }
    try spinUntil({ !reader.isRunning }, seconds: 15)
    try expect(reader.terminationStatus == 0, "another process receives all original items")
}

@MainActor
func readTestDrag(_ token: UUID) throws {
    let items = try unwrap(testDraggingBoard(token).pasteboardItems)
    try expect(items.count == 3, "three promised items")
    let data = try unwrap(items[1].data(forType: .png))
    let source = try unwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try unwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    try expect(image.width == 84 && image.height == 42, "original drag image dimensions")
    try expect(items[0].string(forType: .string) == "aa,\"b\"\nx", "original drag text")
    try expect(
        items[2].string(forType: .URL) == "https://example.org/a?x=%20&utm_medium=social&a=1#test", "original drag link"
    )
}

@MainActor
private func checkPickerEvents(_ panel: SearchPanel, session: Session, expected: String) throws {
    let window = panel.window
    func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
    let body = try unwrap(window.contentView)
    body.layoutSubtreeIfNeeded()
    let table = try unwrap(descendants(body).compactMap { $0 as? NSTableView }.first)
    let field = try unwrap(window.firstResponder as? NSTextView)
    let version = session.board.changeCount
    field.setMarkedText(
        "に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    try expect(
        field.hasMarkedText() && !(try panel.route(stroke(36))) && !(try panel.route(stroke(53)))
            && version == session.board.changeCount && panel.visible, "marked text stays under input method control")
    field.unmarkText()
    panel.searchFor("")
    body.layoutSubtreeIfNeeded()
    let cell = try unwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
    try expect(
        table.accessibilityLabel() == tr("results") && !(cell.accessibilityLabel() ?? "").isEmpty,
        "VoiceOver names for results and individual rows")
    let rect = table.rect(ofRow: 1)
    let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
        try unwrap(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    let menu = try unwrap(table.menu(for: mouse(.rightMouseDown)))
    try expect(menu.numberOfItems > 0 && panel.selection == 1, "secondary click selects the row")
    // Send only to this test window. No CGEvents on the user's desktop.
    window.sendEvent(try mouse(.leftMouseDown))
    try expect(panel.visible && version == session.board.changeCount, "no paste before release")
    window.sendEvent(try mouse(.leftMouseUp))
    try drain(session)
    try expect(!panel.visible, "single click closes the picker")
    try expect(session.board.string(forType: .string) == expected, "single click pastes after drag threshold")
}

/// AppKit windows with synthetic work areas. All input is sent to this
/// process only, without changing displays, keyboard sources or the desktop.
@MainActor
func checkPanelLayout() throws {
    let l = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let title = String(repeating: "長い行 👩🏽‍💻 очень длинная строка ", count: 40)
    for n in 0..<18 { try l.insert(Payload(text: "\(n) \(title)"), prefs: Preferences()) }
    let s = try Session(library: l, board: .withUniqueName(), defaults: nil, demo: true)
    let picker = SearchPanel(s)
    let window = picker.window
    let body = try unwrap(window.contentView)
    let origin = NSScreen.main?.visibleFrame.origin ?? .zero
    let version = s.board.changeCount
    func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
    let table = try unwrap(descendants(body).compactMap { $0 as? NSTableView }.first)
    for work in [
        NSRect(origin: origin, size: NSSize(width: 1024, height: 600)),
        NSRect(origin: origin, size: NSSize(width: 3456, height: 2150)),
    ] {
        for theme in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: theme)
            for large in [false, true] {
                s.prefs.panelScale = large ? 6 : nil
                let location = NSPoint(x: work.width == 1024 ? work.maxX - 1 : work.minX + 1, y: work.minY + 1)
                picker.open(.history, at: location, visibleFrame: work)
                body.layoutSubtreeIfNeeded()
                try expect(
                    work.contains(window.frame) && window.frame.size == NSSize(width: 458, height: 405),
                    "picker fits work area and keeps compact size")
                try expect(picker.lineHeight == (large ? 50 : 32), "row height reflects display settings")
                picker.setFilter(HistoryFilter(period: .week))
                try expect(try picker.route(stroke(121)), "keyboard page navigation")
                body.layoutSubtreeIfNeeded()
                let rect = table.rect(ofRow: picker.selection)
                try expect(
                    picker.selection == 9 && table.visibleRect.contains(rect),
                    "selection in view after scrolling, index \(picker.selection), row \(rect), viewport \(table.visibleRect), height \(picker.lineHeight)"
                )
                let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                let click = try unwrap(
                    NSEvent.mouseEvent(
                        with: .rightMouseDown, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                try expect(table.menu(for: click)?.item(withTitle: tr("action.smart")) != nil, "mouse menu after zoom")
                let cell = try unwrap(table.view(atColumn: 0, row: picker.selection, makeIfNecessary: true))
                try expect(!(cell.accessibilityLabel() ?? "").isEmpty, "long result still has an accessibility name")
                try expect(try picker.route(stroke(37, mods: .command)) && picker.route(stroke(49)), "toggle selection")
                body.layoutSubtreeIfNeeded()
                try expect(
                    picker.marked.count == 1 && table.visibleRect.contains(table.rect(ofRow: picker.selection)),
                    "selection remains interactive and visible above the action bar")
                try expect(try picker.route(stroke(53)) && picker.visible, "first Esc leaves multi selection")
                try expect(try picker.route(stroke(53)) && !picker.visible, "second Esc closes panel")
            }
        }
    }
    try expect(s.board.changeCount == version, "navigation and cancel preserve clipboard")
    try s.finish()
}
