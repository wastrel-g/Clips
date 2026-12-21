import AppKit
import CryptoKit

@MainActor
func measureResponsiveness(_ directory: URL, result: URL? = nil) throws {
    let domain = "dev.wstrl.Clips.tests." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    var p = Preferences()
    p.maxItems = 1000
    p.ocr = false
    defaults.set(try JSONEncoder().encode(p), forKey: "preferences.v1")

    var log = [Measurements.header]
    func median(_ name: String, times: Int = 21, _ run: () throws -> Void) rethrows -> Double {
        try run()
        var samples = [Double]()
        for _ in 0..<times {
            let start = ProcessInfo.processInfo.systemUptime
            try run()
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        let values = Measurements(name, samples)
        log.append(values.row)
        return values.median
    }
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let source = try Library(vault)
    for i in 0..<1000 {
        let marker = String(format: " marker%04d", i)
        let filler = String(repeating: "x", count: 10000 - marker.utf8.count)
        try source.insert(Payload(text: filler + marker), prefs: p)
    }
    let reopen = try median("library.1000.open") {
        let opened = try Library(vault)
        try expect(
            opened.records.count == 1000 && opened.records.allSatisfy { $0.searchIndex != nil },
            "rebuild the full search index on open")
    }
    let order = source.records.reversed().map(\.captureID)
    let expected = source.records.reversed().map(\.title).joined(separator: "\n")
    let joined = try median("history.1000.join") {
        let value = try source.batchPayload(order, separator: .line, prefs: p)
        try expect(value.text == expected, "all 1000 full texts in selection order, without truncation")
    }
    print(String(format: "Median join of 1000 x 10000 characters including validation %.2f ms", joined))
    let sample = Folder(
        name: "Examples",
        snippets: (1...8000).map {
            Snippet(name: "Item \($0)", text: String(repeating: "x", count: 1030))
        })
    try source.saveFolders([sample])
    let session = try Session(library: source, board: .withUniqueName(), defaults: defaults, demo: true)
    defer { try? session.finish() }
    let snapshot = session.snapshot
    let menus = Menus(session)
    let menu = NSMenu()
    let topLevel = try median("menu.8000.open") {
        menus.populate(menu, .main)
        try expect(menu.numberOfItems > 0, "main menu is available")
    }
    let examples = try unwrap(menu.items.first { $0.title == "Examples" }?.submenu)
    examples.delegate?.menuNeedsUpdate?(examples)
    try expect(examples.numberOfItems == 8000, "the deferred folder contains all snippets")
    menu.removeAllItems()
    let blank = try median("search.1000.empty") { try expect(snapshot.rows(.history).count == 1000, "all rows") }
    let common = try median("search.1000.all") {
        try expect(snapshot.rows(.history, matching: "marker").count == 1000, "all matching rows")
    }
    let short = try Library(Vault(key: SymmetricKey(size: .bits256)))
    for i in 1...30 { try short.insert(Payload(text: "Item \(i)"), prefs: p) }
    let normal = SearchSnapshot(history: short.records, folders: [], snippetIndex: [:], prefs: p)
    let small = try median("search.30.empty") { try expect(normal.rows(.history).count == 30, "short history") }
    print(
        String(
            format:
                "Search median of 21, 1000 x 10000 characters. Empty %.2f ms, all matching %.2f ms, 30 short rows %.2f ms",
            blank, common, small))
    let panel = SearchPanel(session)
    panel.open(.history)
    var i = 0
    let display = try median("panel.1000.query") {
        i += 1
        panel.searchFor("marker")
        panel.searchFor(String(format: "marker%04d", i))
        let limit = Date().addingTimeInterval(3)
        let goal = Pick.history(snapshot.history[999 - i].id)
        while (panel.count != 1 || panel.selectedItem != goal) && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        try expect(panel.count == 1 && panel.selectedItem == goal, "latest query wins")
    }
    panel.hide()
    print(String(format: "Median query to selected result %.2f ms", display))

    let templates = (0..<60).map { folder in
        Folder(
            name: "Replies \(folder)",
            snippets: (0..<100).map {
                Snippet(name: "Ответ \($0)", text: String(repeating: "Готовый ответ ", count: 10) + "\($0)")
            })
    }
    try short.saveFolders(templates)
    let sampleSession = try Session(library: short, board: .withUniqueName(), defaults: nil, demo: true)
    let library = sampleSession.snapshot
    let absent = try median("search.6000.none") {
        try expect(library.rows(.main, matching: "ватрушка").isEmpty, "no false match in 6000 short snippets")
    }
    try sampleSession.finish()
    let repeated = try Library(
        Vault(url: directory.appendingPathComponent("repeat.sqlite"), key: SymmetricKey(size: .bits256)))
    let body = Payload([[Flavor(BoardType.pdf.rawValue, Data(repeating: 4, count: 8 * mebibyte))]])
    let original = try unwrap(repeated.insert(body, prefs: p))
    let duplicate = try median("history.8MiB.repeat") {
        let capture = repeated.records.first?.captureID
        try expect(
            try repeated.insert(body, prefs: p) == original && repeated.records.first?.captureID != capture,
            "same record, new capture")
    }
    print(
        String(
            format:
                "Medians in ms. Reindex 1000 items %.2f, top menu 1000 + 8000 %.2f, no match 30 + 6000 %.2f, repeat 8 MiB %.2f",
            reopen, topLevel, absent, duplicate))

    let xml = try SnippetXML.encode([sample])
    let editor = EditorState(session)
    editor.exportXML()
    try expect(session.xmlBusy, "editor shows busy state before encoding")
    let deadline = Date().addingTimeInterval(4)
    var cancelled = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
        editor.cancel()
        cancelled = true
    }
    while session.xmlBusy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    try expect(
        cancelled && !session.xmlBusy && session.folders == [sample],
        "editor remains interactive and cancellation preserves snippets")
    let parse = try median("xml.8000.decode") {
        try expect(try SnippetXML.decode(xml).first?.snippets.count == 8000, "large XML decode")
    }
    let encode = try median("xml.8000.encode") {
        try expect(try SnippetXML.encode([sample]) == xml, "large XML encode")
    }
    print(
        String(
            format: "XML median of 21, 8000 snippets (%d bytes). Decode %.2f ms, encode with verification %.2f ms",
            xml.count, parse, encode))
    if let result {
        try (log.joined(separator: "\n") + "\n").write(to: result, atomically: true, encoding: .utf8)
    }
}
