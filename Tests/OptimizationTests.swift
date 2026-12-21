import AppKit
import CryptoKit

@MainActor
func checkOptimizations(_ directory: URL) throws {
    try checkBodyReuse(directory)
    try checkBoundedPreviews()
    try checkSearchIndexes()
    try checkDeferredMenu()
    try checkDefaultHistoryPages()
}

private func checkBodyReuse(_ directory: URL) throws {
    let url = directory.appendingPathComponent("payloads.sqlite")
    let key = SymmetricKey(size: .bits256)
    let lib = try Library(Vault(url: url, key: key))
    var p = Preferences()
    let large = Flavor(BoardType.pdf.rawValue, Data(repeating: 3, count: mebibyte))
    let text = Flavor(BoardType.string.rawValue, Data("Example".utf8))
    var value = Payload([[large, text]], source: "app.one")
    let first = try unwrap(lib.insert(value, prefs: p))
    try lib.setPinned(true, captureID: first, prefs: p)
    try withFixture(
        url,
        sql: """
            CREATE TRIGGER protectBody BEFORE INSERT ON vault WHEN NEW.id LIKE 'body/%'
            BEGIN SELECT RAISE(FAIL,'rewritten'); END;
            """)
    try expect(try lib.insert(value, prefs: p) == first, "repeat skips encrypted body write")
    try expect(
        lib.records.first?.isPinned == true && lib.records.first?.captureID != first,
        "metadata still updates on reuse")
    value.source = "app.two"
    try mustFail("source change requires body write") { _ = try lib.insert(value, prefs: p) }
    try expect(try lib.payload(first).source == "app.one" && lib.records.first?.source == "app.one", "rollback")
    try withFixture(url, sql: "DROP TRIGGER protectBody")
    try expect(try lib.insert(value, prefs: p) == first, "repeat from new source")
    value.items[0].reverse()
    try expect(try lib.insert(value, prefs: p) == first, "flavor order shares digest")
    try expect(try Library(Vault(url: url, key: key)).payload(first) == value, "full ordered payload survives reopen")
    p.duplicates = .ignore
    try expect(try lib.insert(value, prefs: p) == nil, "ignore is still honored")
    p.duplicates = .keep
    try expect(try lib.insert(value, prefs: p) != first && lib.records.count == 2, "keep still stores both")
}

@MainActor
private func checkSearchIndexes() throws {
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let lib = try Library(vault)
    var p = Preferences()
    p.maxItems = 300
    for i in 0..<120 {
        let body = Payload(text: String(repeating: "я", count: 5000) + " marker\(i)")
        try lib.insert(body, prefs: p)
    }
    let reopened = try Library(vault)
    reopened.sortOnly(.used)
    try expect(
        reopened.records == lib.records && reopened.records.allSatisfy { $0.searchIndex != nil },
        "parallel startup builds the same ordered index")
    let samples = [
        "Кофе", "кофе", "Ｃａｆｅ", "счёт", "café", "привет👋", "東京", "エ", "ｶﾀｶﾅ", "й", "Straße",
        "①", "¹", "☀", "한", "한", "が", "か\u{3099}", "coffee",
    ]
    let folder = Folder(name: "Replies", snippets: samples.map { Snippet(name: "Item", text: $0) })
    let filler = (1...3).map { i in
        Folder(name: "Other \(i)", snippets: (0..<80).map { Snippet(name: "Entry", text: "xx\($0)") })
    }
    try lib.saveFolders([folder] + filler)
    let state = try Session(library: lib, board: .withUniqueName(), defaults: nil, demo: true)
    defer { try? state.finish() }
    try expect(
        state.snippetIndex.count >= 240 && state.snippetIndex[folder.snippets[0].id] != nil,
        "total size across many small folders drives indexing")
    let editor = EditorState(state)
    for query in [
        "кофе", "счет", "Cafe", "👋", "東京", "カタカナ", "エ", "и", "replies item", "repl café", "strasse",
        "1", "１", "☀️", "한", "한", "が", "か\u{3099}", "ﬁ",
    ] {
        let expected = folder.snippets.filter { snippet in
            query.split(separator: " ").allSatisfy { word in
                [snippet.name, snippet.text, folder.name].contains { $0.localizedStandardContains(String(word)) }
            }
        }
        let matches = state.rows(.folder(folder.id), matching: query)
        editor.query = query
        try expect(matches.map(\.pick) == expected.map { .snippet($0.id) }, "preserve localized match \(query)")
        try expect(editor.visibleSnippets == expected, "editor and results agree")
    }
    let before = state.snapshot
    var folders = state.folders
    let key = folders[0].snippets[0].id
    folders[0].snippets[0].text = "Changed"
    state.updateFolders(folders, delay: true)
    try expect(
        state.rows(.snippets, matching: "Changed").map(\.pick) == [.snippet(key)]
            && before.rows(.snippets, matching: "Changed").isEmpty,
        "typing updates the index without mutating an existing search snapshot")
    let moved = folders[0].snippets.removeFirst()
    folders[3].snippets.append(moved)
    folders.swapAt(1, 2)
    state.updateFolders(folders, delay: true)
    try expect(
        state.rows(.folder(folders[3].id), matching: "Changed").map(\.pick) == [.snippet(key)]
            && state.snippetIndex.count == before.snippetIndex.count,
        "folder reorder and move preserve searchable data")
    folders[3].snippets[0].enabled = false
    folders[3].snippets[1].text = ""
    state.updateFolders(folders, delay: true)
    try expect(state.snippetIndex.count == before.snippetIndex.count - 2, "drop disabled and emptied entries")
    folders[1].enabled = false
    state.updateFolders(folders, delay: true)
    try expect(state.rows(.snippets, matching: "Changed").count == 1, "editing and crossing index threshold")
    try expect(state.snippetIndex.isEmpty, "no unused short indexes in a smaller library")
    folders[0].snippets[0].text = String(repeating: "Z", count: 500)
    state.updateFolders(folders, delay: true)
    try expect(state.snippetIndex.count == 1, "a long snippet is always indexed")
    state.updateFolders(before.folders, delay: true)
    try expect(state.snippetIndex == before.snippetIndex, "crossing the threshold back rebuilds unchanged folders")
}

@MainActor
private func checkDeferredMenu() throws {
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    for i in 0..<28 { try lib.insert(Payload(text: "Copy \(i)"), prefs: Preferences()) }
    let folder = Folder(name: "One", snippets: (0..<20).map { Snippet(name: "S\($0)", text: "T\($0)") })
    try lib.saveFolders([folder])
    let state = try Session(library: lib, board: .withUniqueName(), defaults: nil, demo: true)
    defer { try? state.finish() }
    state.prefs.folderSize = 20
    state.prefs.inlineCount = 0
    let menus = Menus(state)
    let menu = NSMenu()
    menus.populate(menu, .main)
    let deferred = menu.items.compactMap(\.submenu).filter { $0.delegate != nil }
    try expect(deferred.count == 2 && deferred.allSatisfy { $0.numberOfItems == 1 }, "defer large submenus")
    for submenu in deferred {
        submenu.delegate?.menuNeedsUpdate?(submenu)
        submenu.delegate?.menuNeedsUpdate?(submenu)
        try expect(
            submenu.items.compactMap { $0.representedObject as? Pick }.count == 20,
            "opening twice never duplicates menu rows")
    }
    state.prefs.numericShortcuts = true
    menus.populate(menu, .main)
    try expect(
        menu.items.compactMap(\.submenu).first?.items.first?.keyEquivalent == "1",
        "keyboard equivalent available before opening the first page")
    let numbered = try unwrap(menu.items.first(where: { $0.title == "One" })?.submenu)
    try expect(
        numbered.numberOfItems == 10 && numbered.items.last?.keyEquivalent == "0",
        "only rows with shortcuts need to exist before the folder opens")
    numbered.delegate?.menuNeedsUpdate?(numbered)
    try expect(
        numbered.items.compactMap { $0.representedObject as? Pick } == folder.snippets.map { .snippet($0.id) },
        "loading the rest preserves the first ten rows")
}

@MainActor
private func checkDefaultHistoryPages() throws {
    let domain = "dev.wstrl.Clips.tests." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    var p = Preferences()
    p.maxItems = 150
    defaults.set(try JSONEncoder().encode(p), forKey: "preferences.v1")
    let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
    for i in 0..<137 { try lib.insert(Payload(text: "Copy \(i)"), prefs: p) }
    let pinned = try unwrap(lib.records.last?.captureID)
    try lib.setPinned(true, captureID: pinned, prefs: p)
    let session = try Session(library: lib, board: .withUniqueName(), defaults: defaults, demo: true)
    defer { try? session.finish() }
    let menus = Menus(session)
    let menu = NSMenu()
    for startZero in [true, false] {
        session.prefs.startZero = startZero
        session.prefs.numericShortcuts = true
        session.prefs.inlineCount = 0
        menus.populate(menu, .history)
        let pages = menu.items.compactMap(\.submenu).filter { $0.delegate != nil }
        // First pin is separate. Its first nine neighbours must keep their keys.
        let ready = menu.items.compactMap(\.submenu).flatMap(\.items).filter { !$0.keyEquivalent.isEmpty }
        try expect(ready.count == 10, "first ten numeric shortcuts exist before opening")
        try expect(
            pages.count == 13 && pages.allSatisfy { $0.numberOfItems == 1 }, "defer standard ten-row history pages")
        var actual = [Pick]()
        var keys = [String]()
        for submenu in menu.items.compactMap(\.submenu) {
            submenu.delegate?.menuNeedsUpdate?(submenu)
            submenu.delegate?.menuNeedsUpdate?(submenu)
            for item in submenu.items {
                if let pick = item.representedObject as? Pick {
                    actual.append(pick)
                    if !item.keyEquivalent.isEmpty { keys.append(item.keyEquivalent) }
                }
            }
        }
        try expect(actual == session.rows(.history).map(\.pick), "pinned and ordinary groups load in order")
        try expect(keys.joined() == (startZero ? "0123456789" : "1234567890"), "exactly ten ordered keys")
    }
}

private func checkBoundedPreviews() throws {
    let source = String(repeating: "A🐝бe\u{301}", count: 100_000)
    let bytes = Data([42, 43]) + Data(source.utf8)
    let payload = Payload([[Flavor(BoardType.string.rawValue, bytes.dropFirst(2))]])
    let cut = try unwrap(payload.excerpt(160_000))
    try expect(cut.value == source.prefix(160_000) && cut.more, "sliced UTF-8 respects grapheme boundaries")
    let info = payload.indexDetails
    try expect(info.more && info.title == source.prefix(10000) && info.plain, "bounded display index")
    let txt = try SmartAction.preview.apply(payload, index: 0, prefs: Preferences())
    try expect(
        txt.text == cut.value && txt.note == tr("action.excerpt") && txt.original?.text == source,
        "display only a prefix, paste the complete string")
    let combining = String(repeating: "a" + String(repeating: "\u{301}", count: 20), count: 30)
    try expect(Payload(text: combining).excerpt(20)?.value == String(combining.prefix(20)), "long combining sequence")
    let picture = try ImageFormat.png.encode(fixtureImage(w: 1800, h: 900, alpha: true))
    let body = Payload([[Flavor(BoardType.png.rawValue, picture)]])
    let output = try SmartAction.preview.apply(body, index: 0, prefs: Preferences())
    try expect(
        output.image == nil && output.preview?.width == 720 && output.preview?.height == 360
            && output.original == body, "preview uses one bounded bitmap and pastes original bytes")
}
